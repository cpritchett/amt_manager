//! H.264 decoding for AMT KVM video using openh264.
//!
//! The AMT device sends H.264 access units inside RUD frames; the Flutter
//! side parses the RUD framing and feeds each payload here. This module
//! buffers NALUs with the crate's incremental [`NalParser`], remembers SPS/PPS
//! parameter sets, decodes slices with openh264, and converts the resulting
//! I420 pictures to RGBA for rendering in Flutter.

use std::sync::{Arc, Mutex};

use openh264::{
    decoder::{Decoder, DecoderConfig, Flush},
    formats::YUVSource,
    NalParser, OpenH264API,
};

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

/// Streaming H.264 decoder fed with Annex-B byte chunks.
///
/// Typical use: create one [`H264Decoder`] per KVM session, call
/// [`feed`](H264Decoder::feed) with each RUD video payload, then pull
/// pictures with [`next_frame`](H264Decoder::next_frame).
pub struct H264Decoder {
    nal_parser: NalParser,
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
            nal_parser: NalParser::new(),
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
    /// Returns [`DecodeError::Decoder`] when openh264 rejects the stream
    /// data (e.g. corrupt slices). Recoverable: subsequent feeds continue.
    pub fn feed(&mut self, data: &[u8]) -> Result<(), DecodeError> {
        self.nal_parser.feed(data);
        while let Some(nalu) = self.nal_parser.next() {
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
        self.nal_parser = NalParser::new();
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

    /// Remember an SPS or PPS NALU and rebuild the decoder so the new
    /// configuration takes effect.
    fn store_parameter_set(
        &mut self,
        nalu_with_prefix: &[u8],
        is_sps: bool,
    ) -> Result<(), DecodeError> {
        let target = if is_sps {
            &mut self.spss
        } else {
            &mut self.ppps
        };
        // Replace entries with the same identifying id rather than growing.
        let id = parameter_set_key(nalu_with_prefix);
        target.retain(|old| parameter_set_key(old) != id);
        target.push(nalu_with_prefix.to_vec());

        if self.spss.is_empty() || self.ppps.is_empty() {
            self.decoder = None;
            return Ok(());
        }
        let mut config = Vec::new();
        for s in &self.spss {
            config.extend_from_slice(s);
        }
        for p in &self.ppps {
            config.extend_from_slice(p);
        }
        // Recreate the decoder with DoNotFlush so partial pictures stay
        // buffered inside openh264 until complete.
        let decoder = Decoder::with_api_config(
            OpenH264API::from_source(),
            DecoderConfig::new().flush_after_decode(Flush::NoFlush),
        )
        .map_err(|e| DecodeError::Decoder(e.to_string()))?;
        self.decoder = Some(decoder);
        // Feeding the parameter sets alone primes openh264 without emitting
        // a picture; errors here mean a malformed SPS/PPS.
        if let Some(d) = self.decoder.as_mut() {
            d.decode(&config)
                .map_err(|e| DecodeError::Decoder(e.to_string()))?;
        }
        Ok(())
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
    fn reset_clears_state() {
        let mut d = H264Decoder::new();
        d.feed(&[0x00, 0x00, 0x00, 0x01, 0x06, 0x05]).unwrap();
        d.reset();
        assert!(matches!(d.next_frame(), Err(DecodeError::NoFrame)));
    }
}
