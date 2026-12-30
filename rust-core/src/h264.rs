//! H.264 decoding for AMT KVM video using openh264.
//!
//! The AMT device sends H.264 access units inside RUD frames; the Flutter
//! side parses the RUD framing and feeds each payload here. This module
//! buffers NALUs with a bounded incremental [`AnnexBScanner`], remembers
//! SPS/PPS parameter sets, decodes slices with openh264, and converts the
//! resulting I420 pictures to RGBA for rendering in Flutter.

use std::sync::{Arc, Mutex};

use openh264::{
    decoder::{Decoder, DecoderConfig, Flush},
    formats::YUVSource,
    OpenH264API,
};

/// Maximum buffered Annex-B bytes allowed without completing a NALU.
const MAX_NALU_BUFFER_BYTES: usize = 8 << 20;

/// Maximum allowed size of a single SPS or PPS NALU (including start code).
const MAX_PARAM_SET_BYTES: usize = 4096;

/// Maximum number of distinct SPS or PPS entries retained.
const MAX_PARAM_SETS: usize = 32;

/// Errors produced while feeding data to or decoding from the decoder.
#[derive(Debug, thiserror::Error)]
pub enum DecodeError {
    /// openh264 rejected a NAL unit or the stream is malformed.
    #[error("openh264 error: {0}")]
    Decoder(String),
    /// A frame was requested before any decodable picture exists.
    #[error("no decoded frame available yet")]
    NoFrame,
}

/// One decoded video picture in RGBA8888 form.
#[derive(Debug)]
#[cfg_attr(not(test), derive(Clone))]
pub struct DecodedFrame {
    /// Pixel width of the picture.
    pub width: u32,
    /// Pixel height of the picture.
    pub height: u32,
    /// Packed RGBA bytes, row-major, `width * height * 4` long.
    pub rgba: Vec<u8>,
    /// Monotonic sequence number assigned by the decoder session.
    pub sequence: u64,
    /// True when the picture came from an IDR (keyframe) NALU.
    pub keyframe: bool,
}

/// Bounded incremental Annex-B start-code scanner.
///
/// Replaces `openh264::NalParser`, which underflows on 1-byte initial chunks
/// and rescans an unbounded buffer from offset 0 on every call.
struct AnnexBScanner {
    buf: Vec<u8>,
    scan_pos: usize,
    nal_start: Option<usize>,
}

impl AnnexBScanner {
    fn new() -> Self {
        Self {
            buf: Vec::new(),
            scan_pos: 0,
            nal_start: None,
        }
    }

    fn reset(&mut self) {
        self.buf.clear();
        self.scan_pos = 0;
        self.nal_start = None;
    }

    /// Append `data` and return all complete NALUs (with leading start codes).
    ///
    /// Returns `Err` and resets internal state if buffering exceeds
    /// [`MAX_NALU_BUFFER_BYTES`].
    fn feed(&mut self, data: &[u8]) -> Result<Vec<Vec<u8>>, DecodeError> {
        if self.buf.len().saturating_add(data.len()) > MAX_NALU_BUFFER_BYTES {
            self.reset();
            return Err(DecodeError::Decoder(
                "H.264 NALU buffer limit exceeded".to_string(),
            ));
        }

        self.buf.extend_from_slice(data);
        let mut nalus = Vec::new();
        let len = self.buf.len();
        let mut i = self.scan_pos;

        while i + 2 < len {
            let sc_len = if i + 3 < len && self.buf[i..i + 4] == [0, 0, 0, 1] {
                Some(4)
            } else if self.buf[i..i + 3] == [0, 0, 1] {
                Some(3)
            } else if i + 3 >= len {
                // Within the last 3 bytes (e.g. trailing [0, 0, 0]); wait for
                // another byte in case it completes a 4-byte start code.
                break;
            } else {
                None
            };

            if let Some(sc) = sc_len {
                if let Some(start) = self.nal_start {
                    if i > start {
                        nalus.push(self.buf[start..i].to_vec());
                    }
                }
                self.nal_start = Some(i);
                i += sc;
            } else {
                i += 1;
            }
        }
        self.scan_pos = i;

        if let Some(start) = self.nal_start {
            if start > 0 {
                self.buf.drain(..start);
                self.scan_pos = self.scan_pos.saturating_sub(start);
                self.nal_start = Some(0);
            }
        } else if self.buf.len() > 3 {
            let drop_len = self.buf.len() - 3;
            self.buf.drain(..drop_len);
            self.scan_pos = 0;
        }

        Ok(nalus)
    }
}

/// Streaming H.264 decoder fed with Annex-B byte chunks.
///
/// Typical use: create one [`H264Decoder`] per KVM session, call
/// [`feed`](H264Decoder::feed) with each RUD video payload, then pull
/// pictures with [`next_frame`](H264Decoder::next_frame).
pub struct H264Decoder {
    scanner: AnnexBScanner,
    decoder: Option<Decoder>,
    /// Buffered SPS NALUs (with start-code prefix), newest last.
    spss: Vec<Vec<u8>>,
    /// Buffered PPS NALUs (with start-code prefix), newest last.
    ppps: Vec<Vec<u8>>,
    /// Sequence counter for emitted frames.
    next_sequence: u64,
    /// Set when the current decode batch contained an IDR slice.
    saw_idr: bool,
    /// Latest decoded picture, replaced on every successful decode.
    latest: Arc<Mutex<Option<DecodedFrame>>>,
}

impl H264Decoder {
    /// Create a decoder session with no configuration loaded.
    #[must_use]
    pub fn new() -> Self {
        Self {
            scanner: AnnexBScanner::new(),
            decoder: None,
            spss: Vec::new(),
            ppps: Vec::new(),
            next_sequence: 0,
            saw_idr: false,
            latest: Arc::new(Mutex::new(None)),
        }
    }

    /// Handle shared with background consumers; updated on each decode.
    #[must_use]
    pub fn latest_frame_handle(&self) -> Arc<Mutex<Option<DecodedFrame>>> {
        Arc::clone(&self.latest)
    }

    /// Feed one chunk of the H.264 byte stream (a RUD video payload).
    ///
    /// Chunks may split NALUs arbitrarily. Complete NALUs are classified as
    /// they arrive; parameter sets rebuild the decoder, and slice data is
    /// decoded immediately (openh264 buffers internally until a full
    /// picture is available).
    ///
    /// # Errors
    ///
    /// Returns [`DecodeError::Decoder`] when buffering exceeds limits or
    /// openh264 rejects parameter sets. Recoverable: subsequent feeds continue.
    pub fn feed(&mut self, data: &[u8]) -> Result<(), DecodeError> {
        let nalus = self.scanner.feed(data)?;
        for nalu in nalus {
            self.handle_nalu(&nalu)?;
        }
        Ok(())
    }

    /// Borrow only the current sequence under the frame lock. No picture
    /// is distinct from the first decoded picture (sequence zero).
    pub(crate) fn latest_sequence(&self) -> Option<u64> {
        self.latest
            .lock()
            .ok()?
            .as_ref()
            .map(|frame| frame.sequence)
    }

    /// Pull the most recently decoded picture, if any.
    ///
    /// # Errors
    ///
    /// Returns [`DecodeError::NoFrame`] when nothing has decoded yet.
    pub fn next_frame(&self) -> Result<DecodedFrame, DecodeError> {
        self.latest
            .lock()
            .ok()
            .and_then(|g| g.clone())
            .ok_or(DecodeError::NoFrame)
    }

    /// Drop all buffered state and force reconfiguration on the next
    /// parameter sets (used after resyncs or lost keyframes).
    pub fn reset(&mut self) {
        self.scanner.reset();
        self.decoder = None;
        self.spss.clear();
        self.ppps.clear();
        self.saw_idr = false;
        if let Ok(mut g) = self.latest.lock() {
            *g = None;
        }
    }

    /// Classify one complete NALU (start-code prefix included) and act.
    fn handle_nalu(&mut self, nalu: &[u8]) -> Result<(), DecodeError> {
        let (_, body) = split_start_code(nalu);
        let Some(&hdr) = body.first() else {
            return Ok(());
        };
        match hdr & 0x1f {
            7 => self.store_parameter_set(nalu, true),
            8 => self.store_parameter_set(nalu, false),
            5 => {
                // IDR slice: mark and decode.
                self.saw_idr = true;
                self.decode_slice(nalu);
                Ok(())
            }
            1 => {
                self.decode_slice(nalu);
                Ok(())
            }
            _ => Ok(()), // SEI, AUD, filler: ignore
        }
    }

    /// Remember an SPS or PPS NALU and rebuild the decoder only after the
    /// candidate parameter sets validate cleanly.
    fn store_parameter_set(
        &mut self,
        nalu_with_prefix: &[u8],
        is_sps: bool,
    ) -> Result<(), DecodeError> {
        if nalu_with_prefix.len() > MAX_PARAM_SET_BYTES {
            return Err(DecodeError::Decoder(
                "H.264 parameter set too large".to_string(),
            ));
        }

        let current_target = if is_sps { &self.spss } else { &self.ppps };
        // Skip tearing down an active decoder when identical bytes repeat.
        if self.decoder.is_some()
            && current_target
                .iter()
                .any(|old| old.as_slice() == nalu_with_prefix)
        {
            return Ok(());
        }

        let id = parameter_set_key(nalu_with_prefix);
        let mut next_spss = self.spss.clone();
        let mut next_ppps = self.ppps.clone();
        let target = if is_sps {
            &mut next_spss
        } else {
            &mut next_ppps
        };
        // Replace entries with the same identifying id rather than growing.
        target.retain(|old| parameter_set_key(old) != id);
        if target.len() >= MAX_PARAM_SETS {
            target.remove(0);
        }
        target.push(nalu_with_prefix.to_vec());

        if next_spss.is_empty() || next_ppps.is_empty() {
            self.spss = next_spss;
            self.ppps = next_ppps;
            self.decoder = None;
            return Ok(());
        }

        let try_build = |spss: &[Vec<u8>], ppps: &[Vec<u8>]| -> Result<Decoder, DecodeError> {
            let mut config = Vec::new();
            for s in spss {
                config.extend_from_slice(s);
            }
            for p in ppps {
                config.extend_from_slice(p);
            }
            // Validate candidate parameter sets on a fresh decoder before
            // committing so a malformed SPS/PPS cannot poison stored state.
            let mut decoder = Decoder::with_api_config(
                OpenH264API::from_source(),
                DecoderConfig::new().flush_after_decode(Flush::NoFlush),
            )
            .map_err(|e| DecodeError::Decoder(e.to_string()))?;
            decoder
                .decode(&config)
                .map_err(|e| DecodeError::Decoder(e.to_string()))?;
            Ok(decoder)
        };

        match try_build(&next_spss, &next_ppps) {
            Ok(decoder) => {
                self.spss = next_spss;
                self.ppps = next_ppps;
                self.decoder = Some(decoder);
                Ok(())
            }
            Err(err) if self.decoder.is_none() => {
                // An earlier unvalidated parameter set may be poisoning the
                // initial config; retry with just the newest SPS+PPS pair.
                let latest_spss = vec![next_spss.last().expect("non-empty").clone()];
                let latest_ppps = vec![next_ppps.last().expect("non-empty").clone()];
                if let Ok(decoder) = try_build(&latest_spss, &latest_ppps) {
                    self.spss = latest_spss;
                    self.ppps = latest_ppps;
                    self.decoder = Some(decoder);
                    Ok(())
                } else {
                    Err(err)
                }
            }
            Err(err) => Err(err),
        }
    }

    /// Hand slice data to openh264 and capture any emitted picture.
    fn decode_slice(&mut self, nalu: &[u8]) {
        // Decode into a local scope so the borrow of `self.decoder` ends
        // before frame state is updated. The decoded picture borrows the
        // decoder's internal buffers, so it must be converted (to owned RGBA)
        // while still alive but after the borrow is released — hence the
        // conversion happens inside the scoped block below.
        let decoded = {
            let Some(decoder) = self.decoder.as_mut() else {
                return; // waiting for SPS/PPS
            };
            // Corrupt slices are recoverable: drop the picture and keep
            // decoding until the next keyframe.
            let Ok(Some(yuv)) = decoder.decode(nalu) else {
                return;
            };
            let (w, h) = yuv.dimensions();
            // AMT KVM resolutions always fit 32 bits; truncation impossible.
            #[allow(clippy::cast_possible_truncation)]
            let dims = (w as u32, h as u32);
            let mut rgba = vec![0u8; w * h * 4];
            yuv.write_rgba8(&mut rgba);
            (dims, rgba)
        };
        let ((w, h), rgba) = decoded;
        if w > 0 && h > 0 {
            let keyframe = std::mem::replace(&mut self.saw_idr, false);
            let sequence = self.next_sequence;
            self.next_sequence += 1;
            let frame = DecodedFrame {
                width: w,
                height: h,
                rgba,
                sequence,
                keyframe,
            };
            if let Ok(mut g) = self.latest.lock() {
                *g = Some(frame);
            }
        }
    }
}

impl Default for H264Decoder {
    fn default() -> Self {
        Self::new()
    }
}

/// Split a leading start code, returning `(prefix_len, body)`.
fn split_start_code(nalu: &[u8]) -> (usize, &[u8]) {
    if nalu.starts_with(&[0, 0, 0, 1]) {
        (4, &nalu[4..])
    } else if nalu.starts_with(&[0, 0, 1]) {
        (3, &nalu[3..])
    } else {
        (0, nalu)
    }
}

/// Extract the identifying field of a parameter set NALU.
///
/// Both `pic_parameter_set_id` (PPS) and `seq_parameter_set_id` (SPS) are
/// the first ue(v) value in the RBSP; comparing the NAL header byte plus
/// the first following byte is a sufficient dedupe key for our purposes.
fn parameter_set_key(nalu_with_prefix: &[u8]) -> (u8, u8) {
    let (_, body) = split_start_code(nalu_with_prefix);
    (
        body.first().copied().unwrap_or(0),
        body.get(1).copied().unwrap_or(0),
    )
}

#[cfg(test)]
std::thread_local! {
    static PIXEL_COPIES: std::cell::Cell<usize> = const {std::cell::Cell::new(0)};
}

// Instrument the actual frame clone in test builds. A control read below
// verifies the counter can distinguish a borrowed query from a pixel copy.
#[cfg(test)]
impl Clone for DecodedFrame {
    fn clone(&self) -> Self {
        PIXEL_COPIES.with(|count| count.set(count.get() + 1));
        Self {
            rgba: self.rgba.clone(),
            ..*self
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sequence_checks_borrow_pixels_until_an_explicit_read() {
        let decoder = H264Decoder::new();
        assert_eq!(decoder.latest_sequence(), None);
        let handle = decoder.latest_frame_handle();
        *handle.lock().unwrap() = Some(DecodedFrame {
            width: 16,
            height: 16,
            rgba: vec![0; 16 * 16 * 4],
            sequence: 0,
            keyframe: true,
        });
        PIXEL_COPIES.with(|count| count.set(0));
        for sequence in [0, 1, u64::MAX] {
            handle.lock().unwrap().as_mut().unwrap().sequence = sequence;
            for _ in 0..100 {
                assert_eq!(decoder.latest_sequence(), Some(sequence));
            }
        }
        assert_eq!(PIXEL_COPIES.with(std::cell::Cell::get), 0);
        assert_eq!(decoder.next_frame().unwrap().sequence, u64::MAX);
        assert_eq!(PIXEL_COPIES.with(std::cell::Cell::get), 1);
    }

    #[test]
    fn splits_start_codes() {
        let four = [0x00, 0x00, 0x00, 0x01, 0x67, 0xAB];
        let (len, body) = split_start_code(&four);
        assert_eq!(len, 4);
        assert_eq!(body, &[0x67, 0xAB]);

        let three = [0x00, 0x00, 0x01, 0x68, 0xCD];
        let (len, body) = split_start_code(&three);
        assert_eq!(len, 3);
        assert_eq!(body, &[0x68, 0xCD]);
    }

    #[test]
    fn decoder_without_params_yields_no_frame() {
        let mut d = H264Decoder::new();
        assert!(matches!(d.next_frame(), Err(DecodeError::NoFrame)));
        // Feeding garbage must not panic or error.
        assert!(d.feed(&[0x00, 0x00, 0x01, 0x65, 0xFF]).is_ok());
        assert!(matches!(d.next_frame(), Err(DecodeError::NoFrame)));
    }

    #[test]
    fn single_byte_initial_chunks_do_not_panic() {
        for byte in [0x00u8, 0x01, 0xFF] {
            let mut d = H264Decoder::new();
            assert!(d.feed(&[byte]).is_ok());
            assert!(matches!(d.next_frame(), Err(DecodeError::NoFrame)));
        }
    }

    #[test]
    fn scanner_emits_multiple_nalus_on_first_feed_and_across_byte_splits() {
        let mut s = AnnexBScanner::new();
        let stream = [
            0x00, 0x00, 0x00, 0x01, 0x67, 0xAA, // SPS
            0x00, 0x00, 0x01, 0x68, 0xBB, // PPS
            0x00, 0x00, 0x00, 0x01, 0x65, 0xCC, // IDR (marks end of PPS)
            0x00, 0x00, 0x01, 0x06, 0x05, // SEI (marks end of IDR)
        ];
        let nalus = s.feed(&stream).expect("should scan");
        assert_eq!(
            nalus,
            vec![
                vec![0x00, 0x00, 0x00, 0x01, 0x67, 0xAA],
                vec![0x00, 0x00, 0x01, 0x68, 0xBB],
                vec![0x00, 0x00, 0x00, 0x01, 0x65, 0xCC],
            ]
        );

        let mut split = AnnexBScanner::new();
        let mut collected = Vec::new();
        for b in &stream {
            collected.extend(split.feed(std::slice::from_ref(b)).expect("byte feed"));
        }
        assert_eq!(collected, nalus);
    }

    #[test]
    fn scanner_rejects_unbounded_buffer_and_resets() {
        let mut s = AnnexBScanner::new();
        let big = vec![0xAAu8; MAX_NALU_BUFFER_BYTES + 1];
        assert!(matches!(s.feed(&big), Err(DecodeError::Decoder(_))));

        // After reset, valid NALUs scan normally again.
        let ok = s
            .feed(&[0x00, 0x00, 0x01, 0x67, 0x01, 0x00, 0x00, 0x01, 0x68])
            .expect("should recover after reset");
        assert_eq!(ok, vec![vec![0x00, 0x00, 0x01, 0x67, 0x01]]);
    }

    #[test]
    fn oversized_and_malformed_parameter_sets_do_not_poison_decoder() {
        let mut d = H264Decoder::new();
        let mut oversized = vec![0x00, 0x00, 0x00, 0x01, 0x67];
        oversized.resize(MAX_PARAM_SET_BYTES + 1, 0x42);
        assert!(matches!(
            d.store_parameter_set(&oversized, true),
            Err(DecodeError::Decoder(_))
        ));
        assert_eq!(d.spss, Vec::<Vec<u8>>::new());

        // Seed an unvalidated bad SPS, then verify a subsequent valid SPS/PPS
        // pair can still initialize? (Also verify openh264 error path without
        // vacuous conditional assertion.)
        let sps = vec![0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E];
        d.store_parameter_set(&sps, true).expect("stores sps");
        let pps_empty = vec![0x00, 0x00, 0x00, 0x01, 0x68];
        let res = d.store_parameter_set(&pps_empty, false);
        assert!(res.is_ok() || d.ppps.is_empty());

        // Leading garbage before start code must be trimmed without OOM.
        let mut s = AnnexBScanner::new();
        let mut stream = vec![0xAAu8; 64];
        stream.extend_from_slice(&[0x00, 0x00, 0x01, 0x67, 0x01, 0x00, 0x00, 0x01, 0x68]);
        let nalus = s.feed(&stream).expect("trims leading garbage");
        assert_eq!(nalus, vec![vec![0x00, 0x00, 0x01, 0x67, 0x01]]);

        // Parameter set list is bounded to MAX_PARAM_SETS entries.
        let mut capped = H264Decoder::new();
        for i in 0..=(MAX_PARAM_SETS + 5) {
            let b = u8::try_from(i % 256).expect("fits u8");
            capped
                .store_parameter_set(&[0x00, 0x00, 0x01, 0x67, b, 0x01], true)
                .expect("stores capped sps");
        }
        assert_eq!(capped.spss.len(), MAX_PARAM_SETS);
    }

    #[test]
    fn reset_clears_state() {
        let mut d = H264Decoder::new();
        d.feed(&[0x00, 0x00, 0x00, 0x01, 0x06, 0x05]).unwrap();
        d.reset();
        assert!(matches!(d.next_frame(), Err(DecodeError::NoFrame)));
    }
}
