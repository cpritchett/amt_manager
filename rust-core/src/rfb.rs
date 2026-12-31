//! RFB (VNC 3.8) client for the Intel AMT KVM redirection channel.
//!
//! After the CIRA handshake's `0x41` data-transfer-start opener, the device
//! speaks RFB on the same socket. This module implements the client side of
//! that protocol — version exchange, security selection, ServerInit parsing,
//! encoding/pixel-format negotiation, framebuffer updates (RAW and zlib-
//! compressed RLE tiles), and periodic refresh requests — mirroring the
//! original MeshCommander JS client.
//!
//! The decoded desktop lives in a persistent RGBA framebuffer; every
//! completed update produces a full-frame snapshot that FFI callers pull
//! with [`RfbClient::next_frame`].

use std::collections::VecDeque;
use std::io;

/// Maximum accepted desktop width or height (pixels).
const MAX_FB_DIM: u32 = 8192;

/// Maximum accepted desktop pixel count (128 MiB RGBA max).
const MAX_FB_PIXELS: usize = 33_554_432;

/// Maximum undecoded RFB accumulator size before closing the session.
const MAX_RFB_ACC_BYTES: usize = 16 << 20;

/// Maximum inflated RLE stream bytes retained before closing the session.
const MAX_PENDING_RLE_BYTES: usize = 16 << 20;

/// Maximum queued RLE tile descriptors across updates.
const MAX_PENDING_TILES: usize = 65_536;

/// Maximum accepted `ServerInit` desktop name length.
const MAX_SERVER_NAME_LEN: u32 = 4096;

/// Validate desktop dimensions and return the RGBA byte length (`w * h * 4`).
fn validate_fb_bytes(w: u32, h: u32) -> Option<usize> {
    if w == 0 || h == 0 || w > MAX_FB_DIM || h > MAX_FB_DIM {
        return None;
    }
    let pixels = usize::try_from(w)
        .ok()?
        .checked_mul(usize::try_from(h).ok()?)?;
    if pixels > MAX_FB_PIXELS {
        return None;
    }
    pixels.checked_mul(4)
}

/// Desktop-size pseudo-encoding advertised alongside real encodings.
const ENCODING_DESKTOP_SIZE: i32 = -223;

/// Raw tile encoding.
const ENCODING_RAW: u32 = 0;

/// RLE tile encoding (zlib-compressed payload).
const ENCODING_RLE: u32 = 16;

/// `FramebufferUpdate` message type.
const MSG_FRAMEBUFFER_UPDATE: u8 = 0;

/// `SetPixelFormat` message type.
const MSG_SET_PIXEL_FORMAT: u8 = 0;

/// `SetEncodings` message type.
const MSG_SET_ENCODINGS: u8 = 2;

/// Bell event.
const EVT_BELL: u8 = 2;

/// `ServerCutText` event.
const EVT_SERVER_CUT_TEXT: u8 = 3;

/// `FramebufferUpdateRequest` message type.
const MSG_FRAMEBUFFER_UPDATE_REQUEST: u8 = 3;

/// One decoded desktop snapshot ready for rendering.
#[derive(Debug, Clone)]
pub struct RfbFrame {
    /// Pixel width of the desktop.
    pub width: u32,
    /// Pixel height of the desktop.
    pub height: u32,
    /// Packed RGBA bytes, row-major (`width * height * 4` long).
    pub rgba: Vec<u8>,
    /// Monotonic sequence number within the session.
    pub sequence: u64,
}

/// Incremental RFB client state machine fed with raw socket bytes.
///
/// Feed everything received after the CIRA handshake with [`feed`]; the
/// client drives the whole RFB conversation itself (version reply, security
/// selection, `ServerInit`, SetEncodings/SetPixelFormat, refresh requests)
/// and decodes updates into a persistent framebuffer.
pub struct RfbClient {
    stage: Stage,
    acc: Vec<u8>,
    fb_width: u32,
    fb_height: u32,
    framebuffer: Vec<u8>,
    sequence: u64,
    pending: Option<RfbFrame>,
    /// Bytes of the current update already consumed; used to re-request a
    /// refresh after each completed update.
    awaiting_update: bool,
    /// Whether the synthetic wake key event has been sent (see [`Self::poll_refresh`]).
    wake_sent: bool,
    /// Persistent zlib inflater for the RLE tile stream. Live AMT firmware
    /// emits ONE continuous zlib stream spanning every RLE tile of a
    /// `FramebufferUpdate` (verified against hardware: a full-screen update
    /// carries 510 tiles whose payloads concatenate into a single stream
    /// that only ends when the session does). The original client matched
    /// this with a persistent `inflateInit(-15)` state reset only on Start.
    /// A fresh per-payload decoder therefore fails with "corrupt deflate
    /// stream" on every tile after the first chunk boundary.
    rle_inflater: RleInflater,
    /// Read cursor into the inflater's decoded-byte buffer. Tiles are parsed
    /// out as their rects complete; unconsumed trailing bytes stay because
    /// the next update's tiles continue the same stream.
    rle_cursor: usize,
    /// RLE tile descriptors waiting for more inflated bytes across updates.
    pending_rle: VecDeque<(u32, u32, u32, u32)>,
}

/// Outcome of attempting to decode one buffered RLE tile.
#[derive(Debug, PartialEq)]
enum TileDecode {
    /// The tile's RLE commands were fully consumed and pixels written.
    Complete,
    /// The decoded stream does not yet hold enough bytes for this tile.
    NeedMore,
    /// The tile data is malformed; skip it.
    Error,
}

impl Default for RfbClient {
    fn default() -> Self {
        Self::new()
    }
}

/// Handshake progress of the RFB conversation.
#[derive(Debug, PartialEq)]
enum Stage {
    /// Waiting for the server's version string ("RFB xxx.yyy\n").
    Version,
    /// Sent our version reply; waiting for the security-types list.
    SecurityTypes,
    /// Selected security type 1 (None); waiting for the `SecurityResult`.
    SecurityResult,
    /// Waiting for `ServerInit`.
    ServerInit,
    /// Negotiation done; consuming framebuffer updates.
    Streaming,
    /// Protocol error or disconnect requested; stop feeding.
    Dead,
}

impl RfbClient {
    /// Do not send synthetic keyboard events on behalf of a relay viewer.
    #[must_use]
    pub fn without_wake_key() -> Self {
        let mut client = Self::new();
        client.wake_sent = true;
        client
    }

    /// Create a fresh client in the initial version-exchange stage.
    #[must_use]
    pub fn new() -> Self {
        Self {
            stage: Stage::Version,
            acc: Vec::new(),
            fb_width: 0,
            fb_height: 0,
            framebuffer: Vec::new(),
            sequence: 0,
            pending: None,
            awaiting_update: false,
            wake_sent: false,
            rle_inflater: RleInflater::new(),
            rle_cursor: 0,
            pending_rle: VecDeque::new(),
        }
    }

    /// Append bytes received from the device.
    ///
    /// Returns the outbound RFB messages the caller must write to the
    /// socket (version reply, security selection, share flag, encoding /
    /// pixel-format setup, refresh requests).
    pub fn feed(&mut self, data: &[u8]) -> Vec<Vec<u8>> {
        if self.stage == Stage::Dead {
            return Vec::new();
        }
        if self.acc.len().saturating_add(data.len()) > MAX_RFB_ACC_BYTES {
            log::warn!("KVM RFB: accumulator exceeded {MAX_RFB_ACC_BYTES} bytes; closing");
            self.kill();
            return Vec::new();
        }
        let mut out = Vec::new();
        self.acc.extend_from_slice(data);
        // Chain every stage that can make progress on the buffered data. A
        // stage handler returns false when it needs more bytes or hit a fatal
        // error; the Streaming stage always terminates the chain because it
        // consumes the accumulator internally.
        loop {
            let before_len = self.acc.len();
            match self.stage {
                Stage::Dead => break,
                Stage::Version => {
                    if !self.try_version(&mut out) {
                        break;
                    }
                }
                Stage::SecurityTypes => {
                    if !self.try_security_types(&mut out) {
                        break;
                    }
                }
                Stage::SecurityResult => {
                    if !self.try_security_result(&mut out) {
                        break;
                    }
                }
                Stage::ServerInit => {
                    if !self.try_server_init(&mut out) {
                        break;
                    }
                }
                Stage::Streaming => {
                    let ok = self.try_streaming(&mut out);
                    if !ok {
                        break;
                    }
                    // Re-request a refresh after each completed update so the
                    // device keeps pushing frames (incremental mode).
                    if self.awaiting_update && self.acc.is_empty() {
                        self.awaiting_update = false;
                        out.push(build_refresh(self.fb_width, self.fb_height, 1));
                    }
                    break;
                }
            }
            // Guard against an infinite loop: stop when this iteration made
            // no progress (no bytes consumed and no outbound messages), which
            // means every remaining stage is waiting for more data.
            if self.acc.len() == before_len && out.is_empty() {
                break;
            }
        }
        out
    }

    /// Pull the most recently completed frame snapshot, if any.
    pub fn next_frame(&mut self) -> Option<RfbFrame> {
        self.pending.take()
    }

    /// Build a periodic full-screen refresh request, or `None` when the
    /// client is not yet streaming (or has died).
    ///
    /// AMT only pushes `FramebufferUpdate`s when the desktop *changes*; on a
    /// static screen it silently ignores refresh requests indefinitely
    /// (verified on hardware: five FURs over ten seconds produced zero
    /// bytes). The pump therefore polls this and writes the result to the
    /// device every second so the viewer recovers from missed updates and
    /// stays in sync even when nothing moves.
    ///
    /// AMT's update engine also sleeps until it receives INPUT: on hardware,
    /// plain FURs produced zero bytes for 30+ seconds, but a single RFB
    /// `KeyEvent` (type 4) woke it and every subsequent FUR returned fresh
    /// tiles. The first refresh after entering Streaming therefore carries a
    /// synthetic no-op key press/release ahead of the FUR so the very first
    /// frame arrives without any user interaction.
    pub fn poll_refresh(&mut self) -> Option<Vec<u8>> {
        if self.stage != Stage::Streaming || self.is_dead() {
            return None;
        }
        let mut msg = Vec::with_capacity(26);
        if !self.wake_sent {
            self.wake_sent = true;
            // Wake AMT's update engine with a modifier-only key press: the
            // original MeshCommander client uses Ctrl (0xffe3) for its own
            // wake/CAD sequences, and a bare modifier types no character on
            // the remote desktop (the earlier keysym 'a' wake visibly typed
            // "aaaa" as the ticker repeated it). Verified on hardware that
            // any key event wakes the engine; modifiers are side-effect free.
            msg.extend_from_slice(&[4u8, 1, 0, 0]);
            msg.extend_from_slice(&0xffe3u32.to_be_bytes());
            msg.extend_from_slice(&[4u8, 0, 0, 0]);
            msg.extend_from_slice(&0xffe3u32.to_be_bytes());
        }
        msg.extend_from_slice(&build_refresh(self.fb_width, self.fb_height, 0));
        Some(msg)
    }

    /// Whether the client hit a protocol error or the stream ended.
    #[must_use]
    pub fn is_dead(&self) -> bool {
        self.stage == Stage::Dead
    }

    /// Transition to [`Stage::Dead`] and release buffered stream state.
    fn kill(&mut self) {
        self.stage = Stage::Dead;
        self.acc.clear();
        self.pending_rle.clear();
        self.rle_inflater.pending.clear();
        self.rle_cursor = 0;
    }

    // --- Handshake stages ---------------------------------------------------

    /// Consume the server version string and send our 3.8 reply.
    ///
    /// Intel AMT announces "RFB 004.000" but only accepts a 3.8 reply;
    /// answering 4.0 makes the device reject the session.
    fn try_version(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        if self.acc.len() < 12 {
            return false;
        }
        let version = String::from_utf8_lossy(&self.acc[..12]).into_owned();
        log::info!("KVM RFB: server announced {version:?}");
        self.acc.drain(..12);
        out.push(b"RFB 003.008\n".to_vec());
        self.stage = Stage::SecurityTypes;
        true
    }

    /// Read the security-type list and select type 1 (None).
    ///
    /// Devices offer `[1, 128]`; selecting 128 (Azure AD) resets the
    /// connection, so only None is supported here.
    fn try_security_types(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        if self.acc.is_empty() {
            return false;
        }
        let count = self.acc[0] as usize;
        if count == 0 {
            log::error!("KVM RFB: no security types offered");
            self.stage = Stage::Dead;
            return false;
        }
        if self.acc.len() < 1 + count {
            return false;
        }
        let types = self.acc[1..=count].to_vec();
        self.acc.drain(..=count);
        if types.contains(&1) {
            out.push(vec![1]);
            self.stage = Stage::SecurityResult;
            true
        } else {
            log::error!("KVM RFB: unsupported security types {types:?}");
            self.stage = Stage::Dead;
            false
        }
    }

    /// Read the `SecurityResult` and send the share flag.
    fn try_security_result(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        if self.acc.len() < 4 {
            return false;
        }
        let status = u32::from_be_bytes([self.acc[0], self.acc[1], self.acc[2], self.acc[3]]);
        self.acc.drain(..4);
        if status != 0 {
            log::error!("KVM RFB: security handshake failed (status {status})");
            self.stage = Stage::Dead;
            return false;
        }
        // Share flag 1: share the desktop, like the original client and the
        // hardware-validated probe.
        out.push(vec![1]);
        self.stage = Stage::ServerInit;
        true
    }

    /// Parse `ServerInit` and kick off encoding / pixel-format negotiation.
    fn try_server_init(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        // ServerInit layout (verified against live hardware and the original
        // client): 2 bytes width, 2 height, 16 bytes pixel format, then a
        // 4-byte name length at offset 20 followed by the desktop name.
        if self.acc.len() < 24 {
            return false;
        }
        self.fb_width = u32::from(u16::from_be_bytes([self.acc[0], self.acc[1]]));
        self.fb_height = u32::from(u16::from_be_bytes([self.acc[2], self.acc[3]]));
        let raw_name_len =
            u32::from_be_bytes([self.acc[20], self.acc[21], self.acc[22], self.acc[23]]);
        if raw_name_len > MAX_SERVER_NAME_LEN {
            log::warn!("KVM RFB: ServerInit name_len {raw_name_len} exceeds limit");
            self.kill();
            return false;
        }
        let name_len = raw_name_len as usize;
        if self.acc.len() < 24 + name_len {
            return false;
        }
        let name = String::from_utf8_lossy(&self.acc[24..24 + name_len]).into_owned();
        self.acc.drain(..24 + name_len);
        log::info!(
            "KVM RFB: ServerInit {}x{} \"{name}\"",
            self.fb_width,
            self.fb_height
        );
        let Some(fb_bytes) = validate_fb_bytes(self.fb_width, self.fb_height) else {
            log::warn!(
                "KVM RFB: invalid ServerInit dimensions {}x{}",
                self.fb_width,
                self.fb_height
            );
            self.kill();
            return false;
        };
        self.framebuffer = vec![0u8; fb_bytes];
        out.push(build_set_encodings());
        out.push(build_set_pixel_format());
        // Incremental flag 1 matches the original client and the
        // hardware-validated probe: AMT delivers the full initial frame
        // regardless, and non-incremental requests are not used by either.
        out.push(build_refresh(self.fb_width, self.fb_height, 1));
        // Do NOT set awaiting_update here: the initial FUR above is already
        // the pending refresh request. Setting it would make the Streaming
        // arm queue a second, duplicate FUR on the next feed() — the device
        // tolerates that poorly (hardware-validated probe sends exactly one).
        self.stage = Stage::Streaming;
        true
    }

    // --- Streaming stage ----------------------------------------------------

    /// Walk one message at a time out of the accumulator.
    fn try_streaming(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        loop {
            if self.acc.is_empty() {
                return true;
            }
            let before = self.acc.len();
            match self.acc[0] {
                MSG_FRAMEBUFFER_UPDATE => {
                    if !self.consume_framebuffer_update(out) {
                        return false;
                    }
                }
                EVT_BELL => {
                    self.acc.drain(..1);
                }
                EVT_SERVER_CUT_TEXT => {
                    if self.acc.len() < 8 {
                        return true;
                    }
                    let raw_len =
                        u32::from_be_bytes([self.acc[4], self.acc[5], self.acc[6], self.acc[7]]);
                    let Ok(len) = usize::try_from(raw_len) else {
                        self.kill();
                        return false;
                    };
                    let Some(total) = 8usize.checked_add(len) else {
                        self.kill();
                        return false;
                    };
                    if len > MAX_RFB_ACC_BYTES {
                        log::warn!("KVM RFB: ServerCutText length {len} exceeds limit");
                        self.kill();
                        return false;
                    }
                    if self.acc.len() < total {
                        return true;
                    }
                    self.acc.drain(..total);
                }
                other => {
                    log::warn!("KVM RFB: unexpected message type {other}; stopping");
                    self.stage = Stage::Dead;
                    return false;
                }
            }
            // Guard against a stalled handler: if this iteration consumed no
            // bytes (e.g. an incomplete FramebufferUpdate waiting for more
            // data), stop instead of spinning forever on the same accumulator.
            if self.acc.len() == before {
                return true;
            }
        }
    }

    /// Consume one `FramebufferUpdate` message, decoding all its rects.
    ///
    /// Returns false when the message is malformed or incomplete in a way
    /// that kills the session. Incomplete-but-valid messages simply wait
    /// for more bytes (the accumulator keeps them).
    ///
    /// RLE tiles are special: their payloads feed a PERSISTENT zlib inflater
    /// (live AMT firmware spans tiles with one continuous stream), and the
    /// decoded tile data is buffered separately. After each rect's payload is
    /// consumed we try to complete as many buffered RLE tiles as the decoded
    /// stream allows; a tile completes when its RLE commands account for
    /// exactly `w * h` pixels.
    fn consume_framebuffer_update(&mut self, out: &mut Vec<Vec<u8>>) -> bool {
        if self.acc.len() < 4 {
            return true;
        }
        let rect_count = u16::from_be_bytes([self.acc[2], self.acc[3]]) as usize;

        // PASS 1 — validate only. The entire FramebufferUpdate (all rect
        // headers and payloads) must be buffered before ANY side effect runs.
        // Feeding RLE payloads into the persistent inflater is irreversible:
        // if a partial update were processed and then re-parsed when more
        // bytes arrive, every payload would be inflated twice and the stream
        // would desync permanently ("deflate decompression error" forever).
        let total_len = match self.validate_framebuffer_update(rect_count) {
            Ok(len) => len,
            Err(false) => return false, // fatal encoding error
            Err(true) => return true,   // incomplete; wait for more bytes
        };

        // PASS 2 — process. The whole update is buffered, so no early return
        // can happen below and no payload can ever be fed twice.
        let mut offset = 4usize;
        let mut completed = false;
        for _ in 0..rect_count {
            let x = u32::from(u16::from_be_bytes([self.acc[offset], self.acc[offset + 1]]));
            let y = u32::from(u16::from_be_bytes([
                self.acc[offset + 2],
                self.acc[offset + 3],
            ]));
            let w = u32::from(u16::from_be_bytes([
                self.acc[offset + 4],
                self.acc[offset + 5],
            ]));
            let h = u32::from(u16::from_be_bytes([
                self.acc[offset + 6],
                self.acc[offset + 7],
            ]));
            let encoding = u32::from_be_bytes([
                self.acc[offset + 8],
                self.acc[offset + 9],
                self.acc[offset + 10],
                self.acc[offset + 11],
            ]);
            offset += 12;

            if encoding == ENCODING_DESKTOP_SIZE.cast_unsigned() {
                // DesktopSize pseudo-rect: validate dimensions before allocating.
                let Some(fb_bytes) = validate_fb_bytes(w, h) else {
                    log::warn!("KVM RFB: invalid DesktopSize dimensions {w}x{h}");
                    self.kill();
                    return false;
                };
                if w != self.fb_width || h != self.fb_height {
                    log::info!("KVM RFB: desktop resized to {w}x{h}");
                    self.fb_width = w;
                    self.fb_height = h;
                    self.framebuffer = vec![0u8; fb_bytes];
                    // Keep `self.pending_rle` aligned with the continuous zlib
                    // stream; out-of-bounds pixels clip safely and the refresh
                    // request below repaints the resized desktop.
                }
                out.push(build_refresh(w, h, 0));
                continue;
            }

            match encoding {
                ENCODING_RAW => {
                    // We negotiate bpp=1 (RGB332), so one byte per pixel.
                    let need = (w * h) as usize;
                    let pixels = self.acc[offset..offset + need].to_vec();
                    self.decode_raw_tile(x, y, w, h, &pixels);
                    offset += need;
                }
                ENCODING_RLE => {
                    let datalen = u32::from_be_bytes([
                        self.acc[offset],
                        self.acc[offset + 1],
                        self.acc[offset + 2],
                        self.acc[offset + 3],
                    ]) as usize;
                    offset += 4;
                    let payload = &self.acc[offset..offset + datalen];
                    // Feed the payload into the PERSISTENT inflater: live AMT
                    // firmware spans tiles with one continuous zlib stream, so
                    // each payload is a continuation chunk, not a standalone
                    // stream. Decoded bytes accumulate in rle_stream.
                    let before_pending = self.rle_inflater.pending.len();
                    if let Err(err) = self.rle_inflater.inflate(payload) {
                        log::warn!("KVM RFB: RLE inflate failed: {err}; closing session");
                        self.kill();
                        return false;
                    }
                    offset += datalen;
                    if self.pending_rle.len() >= MAX_PENDING_TILES {
                        log::warn!("KVM RFB: pending RLE tile queue saturated; closing");
                        self.kill();
                        return false;
                    }
                    let was_empty = self.pending_rle.is_empty();
                    self.pending_rle.push_back((x, y, w, h));
                    // Only retry decoding when the queue was empty or new
                    // inflated bytes arrived (prevents quadratic re-decoding
                    // on zero-byte continuation rects).
                    if (was_empty || self.rle_inflater.pending.len() > before_pending)
                        && !self.drain_rle_tiles()
                    {
                        return false;
                    }
                }
                _ => {}
            }
            completed = true;
        }

        self.acc.drain(..total_len);
        if completed {
            // Any tiles still undecoded remain in `self.pending_rle` so the
            // next update's zlib continuation completes them cleanly.
            self.snapshot_frame();
            self.awaiting_update = true;
        }
        true
    }

    /// Validate that a complete `FramebufferUpdate` of `rect_count` rects is
    /// buffered, returning its total length in bytes.
    ///
    /// Side-effect free by design: on `Err(true)` the update is incomplete
    /// (caller waits for more bytes); on `Err(false)` a fatal encoding or
    /// size error occurred (caller kills the session).
    fn validate_framebuffer_update(&mut self, rect_count: usize) -> Result<usize, bool> {
        let mut offset = 4usize;
        for _ in 0..rect_count {
            let Some(after_header) = offset.checked_add(12) else {
                self.kill();
                return Err(false);
            };
            if self.acc.len() < after_header {
                return Err(true); // rect header not fully arrived
            }
            let w = u32::from(u16::from_be_bytes([
                self.acc[offset + 4],
                self.acc[offset + 5],
            ]));
            let h = u32::from(u16::from_be_bytes([
                self.acc[offset + 6],
                self.acc[offset + 7],
            ]));
            let encoding = u32::from_be_bytes([
                self.acc[offset + 8],
                self.acc[offset + 9],
                self.acc[offset + 10],
                self.acc[offset + 11],
            ]);
            offset = after_header;
            if encoding == ENCODING_DESKTOP_SIZE.cast_unsigned() {
                continue;
            }
            match encoding {
                ENCODING_RAW => {
                    let Some(need) = usize::try_from(w)
                        .ok()
                        .and_then(|ww| usize::try_from(h).ok().and_then(|hh| ww.checked_mul(hh)))
                    else {
                        self.kill();
                        return Err(false);
                    };
                    let Some(end) = offset.checked_add(need) else {
                        self.kill();
                        return Err(false);
                    };
                    if end > MAX_RFB_ACC_BYTES {
                        self.kill();
                        return Err(false);
                    }
                    if self.acc.len() < end {
                        return Err(true);
                    }
                    offset = end;
                }
                ENCODING_RLE => {
                    let Some(after_len) = offset.checked_add(4) else {
                        self.kill();
                        return Err(false);
                    };
                    if self.acc.len() < after_len {
                        return Err(true);
                    }
                    let raw_len = u32::from_be_bytes([
                        self.acc[offset],
                        self.acc[offset + 1],
                        self.acc[offset + 2],
                        self.acc[offset + 3],
                    ]);
                    let Ok(datalen) = usize::try_from(raw_len) else {
                        self.kill();
                        return Err(false);
                    };
                    offset = after_len;
                    let Some(end) = offset.checked_add(datalen) else {
                        self.kill();
                        return Err(false);
                    };
                    if end > MAX_RFB_ACC_BYTES {
                        self.kill();
                        return Err(false);
                    }
                    if self.acc.len() < end {
                        return Err(true);
                    }
                    offset = end;
                }
                other => {
                    log::warn!("KVM RFB: unsupported tile encoding {other}");
                    self.kill();
                    return Err(false);
                }
            }
        }
        Ok(offset)
    }

    /// Drop consumed bytes from the front of the inflater's decoded buffer.
    fn flush_rle_cursor(&mut self) {
        if self.rle_cursor > 0 {
            self.rle_inflater.pending.drain(..self.rle_cursor);
            self.rle_cursor = 0;
        }
    }

    /// Decode buffered RLE tiles while the decoded stream has enough data.
    ///
    /// Returns `false` when a fatal decode error killed the session.
    fn drain_rle_tiles(&mut self) -> bool {
        while let Some(&(x, y, w, h)) = self.pending_rle.front() {
            let Some(total) = usize::try_from(w)
                .ok()
                .and_then(|ww| usize::try_from(h).ok().and_then(|hh| ww.checked_mul(hh)))
            else {
                log::warn!("KVM RFB: RLE tile dimensions overflow at ({x},{y})");
                self.kill();
                return false;
            };
            match self.try_decode_one_rle_tile(x, y, w, h, total) {
                TileDecode::Complete => {
                    self.pending_rle.pop_front();
                }
                TileDecode::NeedMore => break,
                TileDecode::Error => {
                    log::warn!("KVM RFB: RLE tile at ({x},{y}) failed to decode; closing session");
                    self.kill();
                    return false;
                }
            }
        }
        self.flush_rle_cursor();
        true
    }

    /// Attempt to decode exactly one RLE tile from the stream buffer.
    ///
    /// All pixel values are decoded into a local buffer before mutating the
    /// framebuffer or advancing `self.rle_cursor`, so `NeedMore` and `Error`
    /// never leave partial writes or corrupt stream alignment.
    #[allow(clippy::too_many_lines)]
    fn try_decode_one_rle_tile(
        &mut self,
        x: u32,
        y: u32,
        w: u32,
        _h: u32,
        total: usize,
    ) -> TileDecode {
        if total == 0 {
            return TileDecode::Complete;
        }
        if total > MAX_FB_PIXELS {
            return TileDecode::Error;
        }
        let start = self.rle_cursor;
        let Some(window) = self.rle_inflater.pending.get(start..) else {
            return TileDecode::NeedMore;
        };
        let Some(&subencoding) = window.first() else {
            return TileDecode::NeedMore;
        };
        let mut cursor = 1usize;
        let mut pixels = Vec::with_capacity(total.min(64 * 1024));

        match subencoding {
            0 => {
                // RAW literal pixels: exactly `total` bytes follow subencoding.
                let Some(end) = cursor.checked_add(total) else {
                    return TileDecode::Error;
                };
                let Some(slice) = window.get(cursor..end) else {
                    return TileDecode::NeedMore;
                };
                pixels.extend_from_slice(slice);
                cursor = end;
            }
            1 => {
                let Some(&value) = window.get(cursor) else {
                    return TileDecode::NeedMore;
                };
                cursor += 1;
                pixels.resize(total, value);
            }
            2..=16 => {
                let palette_len = subencoding as usize;
                let Some(palette_end) = cursor.checked_add(palette_len) else {
                    return TileDecode::Error;
                };
                let Some(palette) = window.get(cursor..palette_end) else {
                    return TileDecode::NeedMore;
                };
                cursor = palette_end;
                let outcome = Self::decode_packed_palette_indices(
                    window,
                    &mut cursor,
                    total,
                    palette_len,
                    palette,
                    &mut pixels,
                );
                if outcome != TileDecode::Complete {
                    return outcome;
                }
            }
            128 => {
                // Color + run-length pairs.
                while pixels.len() < total {
                    let Some(&value) = window.get(cursor) else {
                        return TileDecode::NeedMore;
                    };
                    cursor += 1;
                    let Some(run) = Self::read_run_length(window, &mut cursor) else {
                        return TileDecode::NeedMore;
                    };
                    let count = run.min(total - pixels.len());
                    pixels.extend(std::iter::repeat_n(value, count));
                }
            }
            code if code > 129 => {
                let palette_len = code as usize - 128;
                let Some(palette_end) = cursor.checked_add(palette_len) else {
                    return TileDecode::Error;
                };
                let Some(palette) = window.get(cursor..palette_end) else {
                    return TileDecode::NeedMore;
                };
                cursor = palette_end;
                while pixels.len() < total {
                    let Some(&index) = window.get(cursor) else {
                        return TileDecode::NeedMore;
                    };
                    cursor += 1;
                    let Some(&value) = palette.get(usize::from(index & 0x7f)) else {
                        return TileDecode::Error;
                    };
                    let run = if index > 127 {
                        let Some(r) = Self::read_run_length(window, &mut cursor) else {
                            return TileDecode::NeedMore;
                        };
                        r
                    } else {
                        1
                    };
                    let count = run.min(total - pixels.len());
                    pixels.extend(std::iter::repeat_n(value, count));
                }
            }
            other => {
                log::warn!("KVM RFB: unknown RLE sub-encoding {other}");
                return TileDecode::Error;
            }
        }

        if pixels.len() != total {
            return TileDecode::NeedMore;
        }
        for (i, value) in pixels.into_iter().enumerate() {
            self.put_tile_pixel(x, y, w, i, value);
        }
        self.rle_cursor = start + cursor;
        TileDecode::Complete
    }

    /// Decode packed-palette indices (sub-encodings 2..=16) into `pixels`.
    fn decode_packed_palette_indices(
        window: &[u8],
        cursor: &mut usize,
        total: usize,
        palette_len: usize,
        palette: &[u8],
        pixels: &mut Vec<u8>,
    ) -> TileDecode {
        let (bits, mask) = if palette_len == 2 {
            (1usize, 1u8)
        } else if palette_len <= 4 {
            (2usize, 3u8)
        } else {
            (8usize, 0xffu8)
        };
        while pixels.len() < total {
            let Some(&byte) = window.get(*cursor) else {
                return TileDecode::NeedMore;
            };
            *cursor += 1;
            let mut shift = 8usize.saturating_sub(bits);
            loop {
                let index = (byte >> shift) & mask;
                let Some(&value) = palette.get(index as usize) else {
                    return TileDecode::Error;
                };
                pixels.push(value);
                if pixels.len() >= total {
                    break;
                }
                if bits == 8 || shift < bits {
                    break;
                }
                shift -= bits;
            }
        }
        TileDecode::Complete
    }

    // --- Tile decoding ------------------------------------------------------

    /// Decode a RAW tile (RGB332 pixels, little-endian per-pixel order).
    fn decode_raw_tile(&mut self, x: u32, y: u32, w: u32, h: u32, data: &[u8]) {
        for row in 0..h {
            for col in 0..w {
                let idx = (row * w + col) as usize;
                if idx >= data.len() {
                    return;
                }
                self.set_pixel_rgb332(x + col, y + row, data[idx]);
            }
        }
    }

    /// Write one pixel of a tile at logical offset `written` (row-major).
    fn put_tile_pixel(&mut self, x: u32, y: u32, w: u32, written: usize, value: u8) {
        if w == 0 {
            return;
        }
        let Ok(width) = usize::try_from(w) else {
            return;
        };
        let col = written % width;
        let row = written / width;
        let (Some(px), Some(py)) = (
            u32::try_from(col).ok().and_then(|c| x.checked_add(c)),
            u32::try_from(row).ok().and_then(|r| y.checked_add(r)),
        ) else {
            return;
        };
        self.set_pixel_rgb332(px, py, value);
    }

    /// Read one RLE run length: a base count plus 255-valued continuations.
    /// Returns `None` if the run length is truncated in `data`.
    fn read_run_length(data: &[u8], cursor: &mut usize) -> Option<usize> {
        let mut run = 1usize;
        loop {
            let &extra = data.get(*cursor)?;
            *cursor += 1;
            run = run.saturating_add(extra as usize);
            if extra != 255 {
                return Some(run);
            }
        }
    }

    /// Expand one RGB332 pixel into the framebuffer at (px, py).
    fn set_pixel_rgb332(&mut self, px: u32, py: u32, v: u8) {
        if px >= self.fb_width || py >= self.fb_height {
            return;
        }
        let Some(idx) = usize::try_from(py)
            .ok()
            .and_then(|y| usize::try_from(self.fb_width).ok().and_then(|w| y.checked_mul(w)))
            .and_then(|row| usize::try_from(px).ok().and_then(|x| row.checked_add(x)))
            .and_then(|pixel| pixel.checked_mul(4))
        else {
            return;
        };
        if idx.checked_add(3).is_none_or(|end| end >= self.framebuffer.len()) {
            return;
        }
        // Same expansion as the original client's _setPixel8/_fixColor.
        let r = v & 0xe0;
        let g = (v & 0x1c) << 3;
        let b_raw = (v & 0x03) << 6;
        let b = if b_raw > 127 { b_raw + 32 } else { b_raw };
        self.framebuffer[idx] = r;
        self.framebuffer[idx + 1] = g;
        self.framebuffer[idx + 2] = b;
        self.framebuffer[idx + 3] = 0xff;
    }

    /// Snapshot the whole framebuffer as a new frame.
    fn snapshot_frame(&mut self) {
        self.sequence += 1;
        self.pending = Some(RfbFrame {
            width: self.fb_width,
            height: self.fb_height,
            rgba: self.framebuffer.clone(),
            sequence: self.sequence,
        });
    }
}

// --- Outbound message builders ----------------------------------------------

/// `SetEncodings`: RLE first, then RAW, plus the `DesktopSize` pseudo-encoding.
///
/// Wire layout (verified against live hardware and the original client):
/// `type(1) padding(1) count(2 BE)` followed by `count` 4-byte encodings —
/// a 4-byte header, not 5.
fn build_set_encodings() -> Vec<u8> {
    let mut msg = vec![MSG_SET_ENCODINGS, 0];
    let encodings = [
        ENCODING_RLE,
        ENCODING_RAW,
        ENCODING_DESKTOP_SIZE.cast_unsigned(),
    ];
    msg.extend_from_slice(
        &u16::try_from(encodings.len())
            .unwrap_or(u16::MAX)
            .to_be_bytes(),
    );
    for enc in encodings {
        msg.extend_from_slice(&enc.to_be_bytes());
    }
    msg
}

/// `SetPixelFormat`: exactly 20 bytes, RGB332 (bpp 8, depth 8).
///
/// The device resets the connection on any malformed frame here, so this
/// layout is verified against live hardware.
fn build_set_pixel_format() -> Vec<u8> {
    let mut msg = Vec::with_capacity(20);
    msg.extend_from_slice(&[MSG_SET_PIXEL_FORMAT, 0, 0, 0]);
    msg.extend_from_slice(&[8, 8, 0, 1]); // bpp, depth, big-endian-flag, true-color
    msg.extend_from_slice(&7u16.to_be_bytes()); // red max
    msg.extend_from_slice(&7u16.to_be_bytes()); // green max
    msg.extend_from_slice(&3u16.to_be_bytes()); // blue max
    msg.extend_from_slice(&[5, 2, 0, 0, 0, 0]); // shifts + padding
    msg
}

/// `FramebufferUpdateRequest`: incremental flag plus the target rectangle.
///
/// Wire layout (verified against live hardware and the original client):
/// `type(1) incremental(1) x(2 BE) y(2 BE) width(2 BE) height(2 BE)` — a
/// 10-byte frame with NO padding field. The RFB 3.8 spec's extra 2 padding
/// bytes after the type make AMT misparse the request (it reads the rect at
/// the wrong offset), so we emit the compact form the device expects.
fn build_refresh(width: u32, height: u32, incremental: u8) -> Vec<u8> {
    let mut msg = Vec::with_capacity(10);
    msg.push(MSG_FRAMEBUFFER_UPDATE_REQUEST);
    msg.push(incremental);
    msg.extend_from_slice(&0u16.to_be_bytes()); // x
    msg.extend_from_slice(&0u16.to_be_bytes()); // y
    msg.extend_from_slice(&u16::try_from(width).unwrap_or(u16::MAX).to_be_bytes());
    msg.extend_from_slice(&u16::try_from(height).unwrap_or(u16::MAX).to_be_bytes());
    msg
}

// --- Zlib handling ------------------------------------------------------------

/// Persistent inflater for the AMT RLE tile stream.
///
/// Live hardware (verified by raw capture against an Intel AMT device) emits
/// ONE continuous zlib stream spanning every RLE tile payload of a session:
/// the first payload carries the `78 9c` zlib header, subsequent payloads are
/// plain stream continuations, and the stream is never terminated until the
/// session ends. The original client matched this with a single persistent
/// `ZLIB.inflateInit(-15)` state that was only reset on Start.
///
/// This wrapper feeds payload bytes into a persistent [`flate2::Decompress`]
/// (zlib framing) and appends the produced plaintext to an output buffer the
/// caller drains as tiles complete.
struct RleInflater {
    decompress: flate2::Decompress,
    /// Decoded bytes not yet consumed by the caller.
    pending: Vec<u8>,
    /// Whether the zlib header has been seen yet (first payload of session).
    started: bool,
}

impl RleInflater {
    fn new() -> Self {
        Self {
            // zlib_header=true: the device's first payload starts with a
            // standard zlib header (0x78 0x9c observed on hardware).
            decompress: flate2::Decompress::new(true),
            pending: Vec::new(),
            started: false,
        }
    }

    /// Feed one RLE payload's compressed bytes; appends decoded plaintext.
    ///
    /// The inflater state persists across calls, so continuation payloads
    /// (which have no header of their own) decode correctly. Advances `in_pos`
    /// via `total_in()` and caps buffered output at [`MAX_PENDING_RLE_BYTES`].
    fn inflate(&mut self, payload: &[u8]) -> io::Result<()> {
        use flate2::{FlushDecompress, Status};
        let mut scratch = vec![0u8; 64 * 1024];
        let mut in_pos = 0usize;
        loop {
            let before_in = self.decompress.total_in();
            let before_out = self.decompress.total_out();
            let status = self
                .decompress
                .decompress(&payload[in_pos..], &mut scratch, FlushDecompress::None)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            let consumed = usize::try_from(self.decompress.total_in() - before_in)
                .map_err(|_| io::Error::other("consumed size overflow"))?;
            let produced = usize::try_from(self.decompress.total_out() - before_out)
                .map_err(|_| io::Error::other("decoded size overflow"))?;
            in_pos = in_pos.saturating_add(consumed);
            if produced > 0 {
                if self.pending.len().saturating_add(produced) > MAX_PENDING_RLE_BYTES {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "RLE inflated buffer exceeded maximum size",
                    ));
                }
                self.pending.extend_from_slice(&scratch[..produced]);
            }
            match status {
                Status::Ok => {
                    // Loop until flate2/miniz_oxide has drained all buffered
                    // dictionary output; miniz_oxide can return Status::Ok
                    // with in_pos == payload.len() and produced <= 32 KiB.
                    if produced == 0 && consumed == 0 {
                        break;
                    }
                }
                Status::BufError => break,
                Status::StreamEnd => {
                    log::warn!("KVM RFB: RLE zlib stream reached end; resetting inflater");
                    self.decompress.reset(true);
                    break;
                }
            }
        }
        self.started = true;
        Ok(())
    }
}

/// Inflate one RLE payload as a standalone stream (test/diagnostic helper).
///
/// Accepts zlib-wrapped data, raw deflate, and uncompressed "stored" blocks.
/// Production decoding uses [`RleInflater`] because live devices span tiles
/// with one continuous stream.
#[cfg(test)]
fn decode_rle_payload(payload: &[u8]) -> io::Result<Vec<u8>> {
    use io::Read;
    if payload.len() > 5 && payload[0] == 0 {
        let stored_len = u16::from_le_bytes([payload[1], payload[2]]) as usize;
        if stored_len == payload.len() - 5 {
            // Uncompressed stored block: skip the 5-byte zlib framing.
            return Ok(payload[5..].to_vec());
        }
    }
    // Try the zlib form first — its header check rejects most raw streams
    // cleanly — then fall back to raw deflate.
    let mut plain = Vec::new();
    if flate2::read::ZlibDecoder::new(std::io::Cursor::new(payload.to_vec()))
        .read_to_end(&mut plain)
        .is_ok()
    {
        return Ok(plain);
    }
    plain.clear();
    flate2::read::DeflateDecoder::new(std::io::Cursor::new(payload.to_vec()))
        .read_to_end(&mut plain)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    Ok(plain)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Drive the client through a scripted conversation and collect output.
    ///
    /// Each chunk is fed repeatedly until the client dies or stops producing
    /// output, so a multi-stage handshake completes even when stages advance
    /// one step per [`RfbClient::feed`] call.
    /// Drive the client through a scripted conversation and collect output.
    ///
    /// All chunks are concatenated into a single stream before feeding, so
    /// every handshake stage can chain in one [`RfbClient::feed`] call —
    /// exactly like a real socket delivering the whole conversation at once.
    fn drive(inputs: &[&[u8]]) -> (RfbClient, Vec<Vec<u8>>) {
        let mut client = RfbClient::new();
        let stream: Vec<u8> = inputs
            .iter()
            .flat_map(|chunk| chunk.iter().copied())
            .collect();
        let out = client.feed(&stream);
        (client, out)
    }

    /// Feed one chunk repeatedly until the client stops consuming bytes.
    fn feed_until_stable(client: &mut RfbClient, data: &[u8]) {
        for _ in 0..16 {
            let before = client.acc.len();
            client.feed(data);
            if client.is_dead() || client.acc.len() == before {
                break;
            }
        }
    }

    #[test]
    fn version_reply_is_38() {
        let (_, out) = drive(&[b"RFB 004.000\n"]);
        assert_eq!(out, vec![b"RFB 003.008\n".to_vec()]);
    }

    #[test]
    fn selects_none_security_and_shares() {
        let mut security = vec![2u8, 1, 128];
        security.extend_from_slice(&[0, 0, 0, 0]); // SecurityResult OK
        let (_, out) = drive(&[b"RFB 003.008\n", &security]);
        assert_eq!(out[1], vec![1]);
        assert_eq!(out[2], vec![1]);
    }

    #[test]
    fn dead_when_only_unsupported_security() {
        let (_, out) = drive(&[b"RFB 003.008\n", &[1, 128]]);
        assert_eq!(out.len(), 1); // only the version reply
    }

    /// Build a spec-shaped `ServerInit`: width, height, 16 bytes of pixel
    /// format, name length at offset 20, then the desktop name.
    fn server_init(width: u16, height: u16, name: &[u8]) -> Vec<u8> {
        let mut init = Vec::with_capacity(24 + name.len());
        init.extend_from_slice(&width.to_be_bytes());
        init.extend_from_slice(&height.to_be_bytes());
        // Pixel format fields (bpp 8, depth 8, little-endian, true color).
        init.extend_from_slice(&[8, 8, 0, 1]);
        init.extend_from_slice(&7u16.to_be_bytes());
        init.extend_from_slice(&7u16.to_be_bytes());
        init.extend_from_slice(&3u16.to_be_bytes());
        init.extend_from_slice(&[5, 2, 0, 0, 0, 0]);
        init.extend_from_slice(&u32::try_from(name.len()).unwrap_or(u32::MAX).to_be_bytes());
        init.extend_from_slice(name);
        init
    }

    #[test]
    fn server_init_triggers_negotiation() {
        let init = server_init(1920, 1080, b"AMT");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (_, out) = drive(&inputs);
        // Messages: version reply, security selection, share flag,
        // SetEncodings, SetPixelFormat, and exactly one initial FUR. The
        // device tolerates a single refresh request; a duplicate (from the
        // old awaiting_update hand-off) desyncs it.
        assert_eq!(out.len(), 6);
        assert_eq!(out[3][0], MSG_SET_ENCODINGS);
        assert_eq!(out[4][0], MSG_SET_PIXEL_FORMAT);
        assert_eq!(out[4].len(), 20);
        assert_eq!(out[5][0], MSG_FRAMEBUFFER_UPDATE_REQUEST);
        // The initial FUR must be incremental (flag 1), matching the
        // hardware-validated probe and the original client.
        assert_eq!(out[5][1], 1);
    }

    #[test]
    fn pixel_format_frame_is_exact() {
        let pf = build_set_pixel_format();
        assert_eq!(pf.len(), 20);
        assert_eq!(
            pf,
            vec![0, 0, 0, 0, 8, 8, 0, 1, 0, 7, 0, 7, 0, 3, 5, 2, 0, 0, 0, 0]
        );
    }

    /// Exact wire bytes for `SetEncodings`, verified against live hardware:
    /// 4-byte header (`type, padding, count BE`) + three 4-byte encodings.
    /// A malformed frame here desyncs the device and resets the connection.
    #[test]
    fn encodings_frame_is_exact() {
        let enc = build_set_encodings();
        assert_eq!(enc.len(), 16);
        assert_eq!(
            enc,
            vec![
                MSG_SET_ENCODINGS, 0, 0, 3, // type, padding, count = 3
                0, 0, 0, 16, // RLE
                0, 0, 0, 0, // RAW
                0xff, 0xff, 0xff, 0x21, // DesktopSize (-223)
            ]
        );
    }

    /// Wrap an RLE tile body the way real AMT devices deliver it: zlib-
    /// compressed inside the rect's data-length field.
    fn zlib_wrap(body: &[u8]) -> Vec<u8> {
        use flate2::{write::ZlibEncoder, Compression};
        use std::io::Write;
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(body).unwrap();
        encoder.finish().unwrap()
    }

    /// Compress `body` as ONE continuous zlib stream split into `chunks`
    /// payload pieces — exactly how live AMT firmware delivers multi-tile
    /// updates (first piece carries the header, the rest are continuations).
    fn zlib_split_stream(body: &[u8], chunks: usize) -> Vec<Vec<u8>> {
        use flate2::{write::ZlibEncoder, Compression};
        use std::io::Write;
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(body).unwrap();
        let full = encoder.finish().unwrap();
        let step = full.len().div_ceil(chunks.max(1));
        full.chunks(step).map(<[u8]>::to_vec).collect()
    }

    #[test]
    fn decodes_rle_solid_tile() {
        // Exercise the tile decoder through a full scripted stream.
        let init = server_init(2, 2, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);
        assert!(!client.is_dead(), "handshake should complete");
        // Build a FramebufferUpdate with one 2x2 RLE solid tile (sub-enc 1).
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        update.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 2]); // x,y,w,h
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        let tile = zlib_wrap(&[1u8, 0xe0]); // solid, RGB332 red, zlib-wrapped
        update.extend_from_slice(&u32::try_from(tile.len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&tile);
        feed_until_stable(&mut client, &update);
        let frame = client.next_frame().expect("frame");
        assert_eq!((frame.width, frame.height), (2, 2));
        // All four pixels should be expanded RGB332 red (0xe0 -> r=224).
        for px in frame.rgba.chunks(4) {
            assert_eq!(px, &[0xe0, 0, 0, 0xff]);
        }
    }

    #[test]
    fn decodes_rle_runs_with_continuation() {
        let init = server_init(4, 1, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);
        // One 4x1 RLE tile: color 0x1c (green), run length 256 encoded as
        // 255 + 1 continuation, zlib-wrapped like the device delivers it.
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        update.extend_from_slice(&[0, 0, 0, 0, 0, 4, 0, 1]);
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        let tile = zlib_wrap(&[128u8, 0x1c, 255, 1]);
        update.extend_from_slice(&u32::try_from(tile.len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&tile);
        feed_until_stable(&mut client, &update);
        let frame = client.next_frame().expect("frame");
        for px in frame.rgba.chunks(4) {
            assert_eq!(px, &[0, 0xe0, 0, 0xff]);
        }
    }

    #[test]
    fn raw_tile_expands_rgb332() {
        let init = server_init(2, 1, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        update.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 1]);
        update.extend_from_slice(&ENCODING_RAW.to_be_bytes());
        update.extend_from_slice(&[0x03, 0xe0]); // blue-ish, red
        feed_until_stable(&mut client, &update);
        let frame = client.next_frame().expect("frame");
        // 0x03: r=0, g=0, b=(3<<6)=192 -> fixColor adds 32 -> 224.
        assert_eq!(&frame.rgba[..4], &[0, 0, 224, 0xff]);
        // 0xe0: r=224.
        assert_eq!(&frame.rgba[4..8], &[224, 0, 0, 0xff]);
    }

    #[test]
    fn desktop_size_pseudo_rect_resizes() {
        let init = server_init(2, 2, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, mut out) = drive(&inputs);
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        update.extend_from_slice(&[0, 0, 0, 0, 0x04, 0x00, 0x03, 0x00]); // 1024x768
        update.extend_from_slice(&ENCODING_DESKTOP_SIZE.cast_unsigned().to_be_bytes());
        out.extend(client.feed(&update));
        assert_eq!((client.fb_width, client.fb_height), (1024, 768));
        // A refresh request was queued in response.
        assert!(out.iter().any(|m| m[0] == MSG_FRAMEBUFFER_UPDATE_REQUEST));
    }

    #[test]
    fn stored_deflate_block_passes_through() {
        // 5-byte zlib-style header with a stored (uncompressed) block.
        let body = vec![128u8, 0xe0, 2]; // sub-enc solid red, run 3
        let mut payload = vec![0u8];
        let body_len = u16::try_from(body.len()).expect("test body fits u16");
        payload.extend_from_slice(&body_len.to_le_bytes());
        payload.extend_from_slice(&(!body_len).to_le_bytes());
        payload.extend_from_slice(&body);
        let decoded = decode_rle_payload(&payload).expect("stored block");
        assert_eq!(decoded, body);
    }

    #[test]
    fn zlib_payload_inflates() {
        use flate2::write::ZlibEncoder;
        use flate2::Compression;
        use std::io::Write;
        let body = vec![128u8, 0xe0, 5];
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&body).unwrap();
        let payload = encoder.finish().unwrap();
        let decoded = decode_rle_payload(&payload).expect("zlib");
        assert_eq!(decoded, body);
    }

    /// Live AMT firmware sends raw deflate (no zlib wrapper) — the original
    /// client used inflateInit(-15). The decoder must accept both forms.
    #[test]
    fn raw_deflate_payload_inflates() {
        use flate2::write::DeflateEncoder;
        use flate2::Compression;
        use std::io::Write;
        let body = vec![128u8, 0xe0, 7];
        let mut encoder = DeflateEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&body).unwrap();
        let payload = encoder.finish().unwrap();
        // Sanity: the raw stream must NOT be valid zlib framing.
        assert_ne!(payload[0], 0x78);
        let decoded = decode_rle_payload(&payload).expect("raw deflate");
        assert_eq!(decoded, body);
    }

    /// Hardware-verified regression test: live AMT firmware emits ONE
    /// continuous zlib stream spanning multiple RLE tiles of a single
    /// `FramebufferUpdate`. A per-payload fresh decoder fails on every tile
    /// after the first ("corrupt deflate stream"); the persistent inflater
    /// must decode all tiles. This mirrors the captured 510-tile full-screen
    /// update at small scale: two tiles whose combined RLE data is split
    /// across payload chunks with the zlib header only on the first chunk.
    #[test]
    fn decodes_multi_tile_continuous_zlib_stream() {
        let init = server_init(4, 2, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);
        assert!(!client.is_dead(), "handshake should complete");

        // Tile A: 2x2 solid red (sub-enc 1). Tile B: 2x2 solid green runs
        // (sub-enc 128, run length 4). Combined RLE body:
        let mut body = vec![1u8, 0xe0]; // tile A: solid red
        body.extend_from_slice(&[128u8, 0x1c, 3]); // tile B: green x4
        // Split the compressed stream into chunks so no chunk after the
        // first is a standalone valid stream.
        let chunks = zlib_split_stream(&body, 3);
        assert!(chunks.len() >= 2, "test needs multiple chunks");

        // One FramebufferUpdate carrying two 2x2 RLE rects. Rect A gets the
        // first chunk; rect B gets the remaining chunks concatenated (the
        // device may bundle continuations however it likes).
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 2];
        update.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 2]); // rect A (0,0) 2x2
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        update.extend_from_slice(&u32::try_from(chunks[0].len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&chunks[0]);
        update.extend_from_slice(&[0, 2, 0, 0, 0, 2, 0, 2]); // rect B (2,0) 2x2
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        let rest: Vec<u8> = chunks[1..].concat();
        update.extend_from_slice(&u32::try_from(rest.len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&rest);

        feed_until_stable(&mut client, &update);
        let frame = client.next_frame().expect("frame");
        assert_eq!((frame.width, frame.height), (4, 2));
        // Tile A region -> red.
        for &(px, py) in &[(0, 0), (1, 0), (0, 1), (1, 1)] {
            let idx = (usize::try_from(py).unwrap_or(0) * 4 + usize::try_from(px).unwrap_or(0)) * 4;
            assert_eq!(
                &frame.rgba[idx..idx + 4],
                &[0xe0, 0, 0, 0xff],
                "pixel ({px},{py}) should be red"
            );
        }
        // Tile B region -> green.
        for &(px, py) in &[(2, 0), (3, 0), (2, 1), (3, 1)] {
            let idx = (usize::try_from(py).unwrap_or(0) * 4 + usize::try_from(px).unwrap_or(0)) * 4;
            assert_eq!(
                &frame.rgba[idx..idx + 4],
                &[0, 0xe0, 0, 0xff],
                "pixel ({px},{py}) should be green"
            );
        }
    }

    /// The persistent inflater must carry state ACROSS `FramebufferUpdate`s
    /// (the device never terminates the stream until the session ends): a
    /// continuation chunk arriving in a later update must inflate without
    /// error and keep the session alive.
    #[test]
    fn continuous_stream_spans_multiple_updates() {
        let init = server_init(2, 2, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);

        // One RLE body covering two sequential 2x2 solid tiles (red then
        // blue), compressed once and split so update 1 gets the header chunk
        // and update 2 gets only continuations.
        let body = vec![1u8, 0xe0, 1u8, 0x03];
        let chunks = zlib_split_stream(&body, 2);
        assert!(chunks.len() >= 2);

        // Update 1: rect (0,0) 2x2 with the first chunk.
        let mut u1 = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        u1.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 2]);
        u1.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        u1.extend_from_slice(&u32::try_from(chunks[0].len()).unwrap_or(u32::MAX).to_be_bytes());
        u1.extend_from_slice(&chunks[0]);
        feed_until_stable(&mut client, &u1);

        // Update 2: another 2x2 rect whose payload is a pure continuation.
        let mut u2 = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
        u2.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 2]);
        u2.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        let cont: Vec<u8> = chunks[1..].concat();
        u2.extend_from_slice(&u32::try_from(cont.len()).unwrap_or(u32::MAX).to_be_bytes());
        u2.extend_from_slice(&cont);
        feed_until_stable(&mut client, &u2);
        assert!(
            !client.is_dead(),
            "session must survive cross-update continuation"
        );
    }

    #[test]
    fn partial_framebuffer_update_is_not_double_fed() {
        // Regression: a FramebufferUpdate split across TCP segments must not
        // feed any RLE payload into the persistent inflater until the WHOLE
        // update is buffered. Feeding early and re-parsing on the next segment
        // would inflate payloads twice and desync the zlib stream forever.
        let init = server_init(4, 2, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (mut client, _out) = drive(&inputs);

        // Two sequential 2x2 solid tiles (red then blue) in ONE update, with
        // the compressed stream split across the two rect payloads.
        let body = vec![1u8, 0xe0, 1u8, 0x03];
        let chunks = zlib_split_stream(&body, 2);
        assert!(chunks.len() >= 2);
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 2];
        update.extend_from_slice(&[0, 0, 0, 0, 0, 2, 0, 2]); // rect A (0,0)
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        update.extend_from_slice(&u32::try_from(chunks[0].len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&chunks[0]);
        update.extend_from_slice(&[0, 2, 0, 0, 0, 2, 0, 2]); // rect B (2,0)
        update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
        let rest: Vec<u8> = chunks[1..].concat();
        update.extend_from_slice(&u32::try_from(rest.len()).unwrap_or(u32::MAX).to_be_bytes());
        update.extend_from_slice(&rest);

        // Deliver the update one byte at a time, as TCP segmentation would.
        for byte in &update {
            client.feed(std::slice::from_ref(byte));
        }
        assert!(!client.is_dead(), "session must survive segmented update");

        let frame = client.next_frame().expect("frame after segmented update");
        assert_eq!((frame.width, frame.height), (4, 2));
        // Tile A region -> red; tile B region -> blue. A double-feed would
        // corrupt the stream and leave these pixels wrong or missing.
        for &(px, py) in &[(0, 0), (1, 0), (0, 1), (1, 1)] {
            let idx = (usize::try_from(py).unwrap_or(0) * 4 + usize::try_from(px).unwrap_or(0)) * 4;
            assert_eq!(
                &frame.rgba[idx..idx + 4],
                &[0xe0, 0, 0, 0xff],
                "pixel ({px},{py}) should be red"
            );
        }
        for &(px, py) in &[(2, 0), (3, 0), (2, 1), (3, 1)] {
            let idx = (usize::try_from(py).unwrap_or(0) * 4 + usize::try_from(px).unwrap_or(0)) * 4;
            assert_eq!(
                &frame.rgba[idx..idx + 4],
                &[0, 0, 0xe0, 0xff],
                "pixel ({px},{py}) should be blue"
            );
        }
    }

    fn connected_client(width: u16, height: u16) -> RfbClient {
        let init = server_init(width, height, b"");
        let inputs: [&[u8]; 4] = [b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &init];
        let (client, _) = drive(&inputs);
        assert!(!client.is_dead());
        client
    }

    fn rle_update(rects: &[(u16, u16, u16, u16, &[u8])]) -> Vec<u8> {
        let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0];
        update.extend_from_slice(&u16::try_from(rects.len()).unwrap().to_be_bytes());
        for &(x, y, w, h, payload) in rects {
            update.extend_from_slice(&x.to_be_bytes());
            update.extend_from_slice(&y.to_be_bytes());
            update.extend_from_slice(&w.to_be_bytes());
            update.extend_from_slice(&h.to_be_bytes());
            update.extend_from_slice(&ENCODING_RLE.to_be_bytes());
            update.extend_from_slice(&u32::try_from(payload.len()).unwrap().to_be_bytes());
            update.extend_from_slice(payload);
        }
        update
    }

    #[test]
    fn rle_subencoding_zero_keeps_last_pixel_and_alignment() {
        let mut client = connected_client(4, 1);
        // Tile A (2x1): subencoding 0 with 2 literal pixels (red, green).
        // Tile B (2x1): subencoding 1 solid blue.
        let tile_stream = zlib_wrap(&[0u8, 0xe0, 0x1c, 1u8, 0x03]);
        let update = rle_update(&[(0, 0, 2, 1, &tile_stream), (2, 0, 2, 1, &[])]);
        feed_until_stable(&mut client, &update);
        assert!(!client.is_dead());
        let frame = client.next_frame().expect("frame");
        assert_eq!(&frame.rgba[0..4], &[0xe0, 0, 0, 0xff]);
        assert_eq!(&frame.rgba[4..8], &[0, 0xe0, 0, 0xff]);
        assert_eq!(&frame.rgba[8..12], &[0, 0, 0xe0, 0xff]);
        assert_eq!(&frame.rgba[12..16], &[0, 0, 0xe0, 0xff]);
    }

    #[test]
    fn rle_palette_oob_kills_session_without_panic() {
        // code > 129: code=130 => palette_len=2, index=2 is OOB.
        let mut c1 = connected_client(2, 1);
        let p1 = zlib_wrap(&[130u8, 0xe0, 0x1c, 2]);
        c1.feed(&rle_update(&[(0, 0, 2, 1, &p1)]));
        assert!(c1.is_dead());

        // subencoding 2..=16: palette_len=3 uses 2-bit mask (3 is OOB).
        let mut c2 = connected_client(2, 1);
        let p2 = zlib_wrap(&[3u8, 0xe0, 0x1c, 0x03, 0xc0]);
        c2.feed(&rle_update(&[(0, 0, 2, 1, &p2)]));
        assert!(c2.is_dead());

        // subencoding 2..=16: palette_len=5 uses 8-bit index (5 is OOB).
        let mut c3 = connected_client(1, 1);
        let p3 = zlib_wrap(&[5u8, 1, 2, 3, 4, 5, 5]);
        c3.feed(&rle_update(&[(0, 0, 1, 1, &p3)]));
        assert!(c3.is_dead());
    }

    #[test]
    fn rejects_oversized_and_zero_dimensions_and_oversized_name() {
        let big_init = server_init(32768, 32768, b"");
        let (c1, _) = drive(&[b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &big_init]);
        assert!(c1.is_dead());

        let long_name = vec![b'A'; 4097];
        let name_init = server_init(4, 4, &long_name);
        let (c2, _) = drive(&[b"RFB 003.008\n", &[2, 1, 128], &[0, 0, 0, 0], &name_init]);
        assert!(c2.is_dead());

        for (w, h) in [(32768u16, 32768u16), (0, 0)] {
            let mut c3 = connected_client(4, 4);
            let mut update = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1];
            update.extend_from_slice(&[0, 0, 0, 0]);
            update.extend_from_slice(&w.to_be_bytes());
            update.extend_from_slice(&h.to_be_bytes());
            update.extend_from_slice(&ENCODING_DESKTOP_SIZE.cast_unsigned().to_be_bytes());
            c3.feed(&update);
            assert!(c3.is_dead(), "DesktopSize {w}x{h} must kill session");
        }
    }

    #[test]
    fn inflater_handles_over_64k_output_and_rejects_zlib_bomb() {
        let mut inflater = RleInflater::new();
        // Compress 150 KiB of deterministic non-constant pattern (> 64 KiB scratch).
        let expected: Vec<u8> = (0..150_000usize)
            .map(|i| u8::try_from(i % 251).expect("mod 251 fits u8"))
            .collect();
        let compressed = zlib_wrap(&expected);
        inflater.inflate(&compressed).expect("should inflate >64 KiB");
        assert_eq!(inflater.pending, expected);

        // Deflate bomb > MAX_PENDING_RLE_BYTES must fail cleanly.
        let mut bomb_inflater = RleInflater::new();
        let zeros = vec![0u8; MAX_PENDING_RLE_BYTES + 4096];
        let bomb = zlib_wrap(&zeros);
        assert!(bomb_inflater.inflate(&bomb).is_err());
    }

    #[test]
    fn pending_rle_tile_survives_across_updates() {
        use flate2::{write::ZlibEncoder, Compression};
        use std::io::Write;
        let mut client = connected_client(2, 2);
        // Stored (uncompressed) zlib stream guarantees splitting mid-tile.
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::none());
        encoder.write_all(&[0u8, 0xe0, 0xe0, 0xe0, 0xe0]).unwrap();
        let full = encoder.finish().unwrap();
        // Split right after subencoding byte + 2 pixels (incomplete 2x2 tile).
        let split_at = 9;
        let (first, rest) = full.split_at(split_at);
        client.feed(&rle_update(&[(0, 0, 2, 2, first)]));
        assert!(!client.is_dead());
        assert_eq!(client.pending_rle.len(), 1);

        // Update 2 supplies the remaining bytes via a continuation chunk.
        client.feed(&rle_update(&[(0, 0, 0, 0, rest)]));
        assert!(!client.is_dead());
        assert!(client.pending_rle.is_empty());
        let frame = client.next_frame().expect("frame");
        for px in frame.rgba.chunks(4) {
            assert_eq!(px, &[0xe0, 0, 0, 0xff]);
        }
    }

    #[test]
    fn oversized_cut_text_and_accumulator_kill_session() {
        let mut c1 = connected_client(4, 4);
        let mut cut = vec![EVT_SERVER_CUT_TEXT, 0, 0, 0];
        cut.extend_from_slice(&u32::MAX.to_be_bytes());
        c1.feed(&cut);
        assert!(c1.is_dead());

        let mut c2 = connected_client(4, 4);
        let big = vec![0u8; MAX_RFB_ACC_BYTES + 1];
        c2.feed(&big);
        assert!(c2.is_dead());
    }

    #[test]
    fn inflater_drains_miniz_oxide_dictionary_output_for_solid_payload() {
        let mut inflater = RleInflater::new();
        let solid = vec![0u8; 100_000];
        let compressed = zlib_wrap(&solid);
        inflater
            .inflate(&compressed)
            .expect("should inflate 100 KiB solid payload");
        assert_eq!(inflater.pending.len(), solid.len());
    }

    #[test]
    fn desktop_size_preserves_pending_rle_alignment_and_inflate_error_kills_session() {
        use flate2::{write::ZlibEncoder, Compression};
        use std::io::Write;
        let mut client = connected_client(4, 4);
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::none());
        // Tile A (2x2 subencoding 0) + Tile B (2x2 solid green).
        encoder
            .write_all(&[0u8, 0xe0, 0xe0, 0xe0, 0xe0, 1u8, 0x1c])
            .unwrap();
        let full = encoder.finish().unwrap();
        let (first, rest) = full.split_at(9);
        client.feed(&rle_update(&[(0, 0, 2, 2, first)]));
        assert_eq!(client.pending_rle.len(), 1);

        // Resize before Tile A completes; pending_rle stays aligned with stream.
        let mut resize = vec![MSG_FRAMEBUFFER_UPDATE, 0, 0, 1, 0, 0, 0, 0];
        resize.extend_from_slice(&6u16.to_be_bytes());
        resize.extend_from_slice(&6u16.to_be_bytes());
        resize.extend_from_slice(&ENCODING_DESKTOP_SIZE.cast_unsigned().to_be_bytes());
        client.feed(&resize);
        assert!(!client.is_dead());
        assert_eq!(client.pending_rle.len(), 1);

        // Finish Tile A and paint Tile B; session stays healthy and aligned.
        client.feed(&rle_update(&[(0, 0, 0, 0, rest), (2, 0, 2, 2, &[])]));
        assert!(!client.is_dead());
        assert!(client.pending_rle.is_empty());

        // Corrupt zlib payload inside consume_framebuffer_update kills session.
        let mut bad = connected_client(2, 2);
        bad.feed(&rle_update(&[(0, 0, 2, 2, &[0x78, 0x9c, 0xff, 0xff])]));
        assert!(bad.is_dead());
    }

    #[test]
    fn truncated_run_length_continuation_waits_without_advancing_cursor() {
        let mut cursor = 0usize;
        assert_eq!(RfbClient::read_run_length(&[255], &mut cursor), None);
        let mut cursor2 = 0usize;
        assert_eq!(RfbClient::read_run_length(&[255, 2], &mut cursor2), Some(258));
        assert_eq!(cursor2, 2);
    }
}
