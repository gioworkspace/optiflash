# Protocol and measurement (Phase 1)

This document describes what the code does. The normative spec is [spec/WIRE_PROTOCOL.md](spec/WIRE_PROTOCOL.md), with [spec/EXPORT_SPEC.md](spec/EXPORT_SPEC.md) for exports. Where this document is more detailed, it describes implementation choices inside the spec's rules.

## 1. Wire format (protocol v1)

Code: `Packages/OptiFlashCore/Sources/OptiFlashCore/Protocol/`.

| Element | Definition | File |
|---|---|---|
| Physical symbol | Torch ON (1) or OFF (0) for one symbol period T = 1/rate | `Wire.swift` |
| Acquisition | 64 symbols: 8 OFF, 8 ON, 16 alternating starting ON, then the 32-bit sync word `0xD391C5A7`, MSB first | `Wire.swift` |
| Packet preamble | 48 symbols: 16 alternating, then the sync word | `Wire.swift` |
| Frame | version (u8 = 1), type (u8 = 1), tag (u16), seq (u16), total (u16), length (u8, 1–32), payload, CRC-16 | `BenchmarkFrame.swift` |
| CRC | CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF), over header and payload. Check value "123456789" → 0x29B1 | `CRC16.swift` |
| Line codes | NRZ: 1 bit = 1 symbol. Manchester: 1 → ON,OFF and 0 → OFF,ON (matches the golden vectors). An invalid Manchester pair becomes an erasure (`nil`) | `LineCode.swift` |
| Bit order | MSB first within each byte; multi-byte fields are big-endian | `Bits.swift` |
| PRBS | xorshift32 (13, 17, 5), seeded from the test seed; each step emits its low byte | `XorShift32.swift` |
| Session tag | CRC-16 of the UTF-8 bytes of the test ID | `BenchmarkFrame.swift` |
| Guard | 8 final OFF symbols. Leftover budget slots stay OFF | `Wire.swift` |

Only the preambles and sync words are raw physical symbols. Frame bytes are line-coded.

**Fit** (`FitCalculator.swift`):
- budget = floor(rate × duration)
- packets = floor((budget − 64 − 8) / (48 + 8 × (11 + n) × f)), where n is the payload length and f is symbols per bit (NRZ 1, Manchester 2)

If no packet fits, TX and RX refuse to start and the UI explains why. Raw patterns (alternating, long_runs, prbs) fill budget − 72 symbols; PRBS is rounded down to whole bytes. Every result matches `golden_vectors.json`, for example 40 sym/s, 120 s, 16 B, NRZ → 17 packets.

## 2. Transmitter

Code: `Transmitter/TransmitEngine.swift`, plus `OptiFlash/Hardware/AVTorchDriver.swift`.

**Scheduling**
- The engine runs on its own thread, never on the MainActor.
- It computes absolute deadlines from one monotonic origin: symbol 0 starts 1 s after START.
- It waits for each deadline with a `DispatchSemaphore` timeout, so cancellation wakes it immediately.
- It commands the torch only at transitions, not on every symbol.

**Timing failures**
- A command more than one symbol period late is never replayed late; the run aborts and logs it.
- The run also aborts after 3 consecutive or 10 total misses of more than half a symbol.
- Repeated torch errors abort the run.

**Cancellation**
- Every torch command is issued under a lock and checked against a generation token.
- Once `cancel()` returns, no ON command can follow. The final OFF is always issued.
- A unit test exercises cancelling from another thread (`testCancelFromAnotherThreadNeverAllowsLaterOn`).

**Safety**
- `Session/SessionState.swift` holds `SafetyPolicy`, which blocks a start if any of these are true:
  - there is no torch, or it is unavailable;
  - the thermal state is serious or critical;
  - the app is inactive, or another session is running;
  - the configuration is invalid or doesn't fit;
  - the shielded, low-brightness confirmation for this session is missing.
- The same policy stops a running session on background, serious or critical thermal state, torch loss or interruption.
- Nothing resumes automatically. Replay from Archive loads a draft only.

**Logging and delivery**
- Each command is logged with its planned deadline, the actual monotonic time before and after the API call, and the call duration.
- An API return proves only that the call returned, not that the LED physically changed.
- TX never reports delivery: its `delivery` metric is always unavailable.

## 3. Receiver pipeline

Code: `Receiver/`. It runs on the camera's video-data queue, never on the MainActor.

1. **Capture** (`CameraController.swift`)
   - The app enumerates the rear wide camera's real 420f/420v formats and the frame rates they support (30/60/120/240 where offered), then picks the preferred or best available one.
   - Late frames are discarded, and every dropped frame is logged with its PTS.
   - Focus and white balance lock during recording.
   - Exposure is either auto, locked at start, or a custom short exposure (target min(T/4, frame time/4), clamped to the device range) where supported.
   - The chosen format, fps and exposure are recorded in the manifest.
2. **ROI** (`PreviewGeometry.swift`, `LumaSampler.swift`)
   - The ROI is placed on the preview and mapped to buffer coordinates with the Core geometry: portrait rotation 90° and aspect-fill crop (other rotations and mirroring are covered by tests).
   - That mapping is cross-checked against `AVCaptureVideoPreviewLayer.captureDevicePointConverted` at zoom 1, and both are logged.
   - The sampler takes the mean of the Y plane over the ROI, honouring the row stride, plus the clip fraction and a background ring. Video-range values are normalised to 0–1.
3. **Levels** (`LevelClassifier.swift`)
   - LOW and HIGH come from the 5th and 95th percentiles over a sliding window of max(2 s, 48 / rate).
   - Thresholds use 15% hysteresis.
   - Below a minimum contrast of 0.04, or between the thresholds without history, a sample is **UNKNOWN**.
4. **Symbol clock** (`SymbolClock.swift`), a slot-based PLL on PTS timestamps
   - It locks on a transition whose width is ≤ T.
   - Each slot is decided by a 2:1 majority of samples in its central 15–85% window; otherwise the slot is an erasure.
   - Phase is corrected at each transition, with gain 0.5 × (1 − width/T).
   - The period is refined only over baselines of ≥ 16 slots (gain 0.25, clamped to ±3%). Short baselines were too noisy at 2.4 samples per symbol.
   - Lock is lost after 4 empty slots or 64 slots without a transition.
5. **Stream decoder** (`StreamDecoder.swift`)
   - It searches for the 32-bit sync word only while in the searching state, and parses a header only after a sync.
   - It consumes the whole frame. On an invalid header, it backtracks to the sync candidate + 1 and counts a rejected candidate.
   - Erasures stay `nil` and are never guessed.
   - The decoder is built from configuration only: rate, line code and pattern type. **It never receives the seed or the expected payload** (see `testDecoderConfigurationNeverCarriesSeed`). It decodes whatever payload arrives.
6. **Completion** (`ReceiverPipeline.completionReason`)
   - The run ends 1 s after the estimated end of the planned window, or after duration + 60 s if acquisition never happened ("timeout: no acquisition").
   - You can also press STOP; incomplete runs still export.

## 4. Verification (after decoding only)

Code: `Benchmark/ReferencePlan.swift`, `Benchmark/BenchmarkVerifier.swift`.

- `ReferencePlan` regenerates the expected symbols and frames from the test ID and seed. The verifier compares only *after* decoding.
- Missing counts are always included: every planned packet that never arrived is in `packet_results.csv` as `missing`, and the packet error rate denominator is the planned packet count.
- Without acquisition, symbol-level alignment is impossible. Those metrics are exported as unavailable, with a reason, rather than as zero.

**Packet outcomes:** correct, crc_failure, erasure, incomplete, wrong_reference_payload, duplicate, or missing. A duplicate counts once.

Key metrics in `benchmark_results.json`. Each metric carries its value, units, numerator, denominator and method, and an unavailable metric is `null` with a reason.

| Metric | Definition |
|---|---|
| `packet_error_rate` | (planned − unique correct) / planned |
| `measured_goodput` | correct unique payload bits / configured trial duration. Acquisition, framing and guard are included in the time |
| `actual_overhead_fraction` | non-payload symbol slots / symbol budget |
| `symbol_substitution_rate` | substitutions / decided symbols aligned from the sync word |
| `symbol_erasure_rate` | (uncertain + never observed) / planned data symbols |
| `substitution_ber`, `bit_erasure_rate` | raw patterns: bit-level after line decoding |
| `payload_substitution_ber` | framed: payload bits of header-valid frames |
| `zero_error_rule_of_three_upper_bound` | 3/n, only when zero errors. Notes that burst errors violate its independence assumption |
| `forward_error_correction` | always unavailable ("FEC is not implemented in Phase 1"). CRC detects errors and is never used to correct them |
| frame timing | delivered fps, frame-interval min/median/p95/max, dropped frames, gaps |
| TX timing | command deadline deviation and API call duration (median/p95/max), deadline misses, torch errors, optical activity duration |

## 5. Clock domains

There are two separate clocks, never mixed:
- **TX**: `SystemMonotonicClock` (`DispatchTime` uptime, ns) on the transmitting phone.
- **RX**: camera sample-buffer PTS (`CMTime`, seconds) on the receiving phone.

Wall-clock ISO timestamps go only in the manifest, for human correlation. The two phones' clocks are never compared, and no cross-device latency is computed.

## 6. Export files

Each session folder contains the following. Write is atomic, and incomplete runs export too.

| File | Role | Contents |
|---|---|---|
| `manifest.json` | both | Protocol version, role, configuration, device model/iOS, camera format/fps/exposure, ROI, timestamps, outcome, stop reason, file list |
| `benchmark_results.json` | both | Metrics array (as above) and the result lines shown in the UI |
| `transmitter_log.csv` | TX | test_id, event_type, symbol_index, expected_state, scheduled_monotonic_ns, command_needed, invocation_monotonic_ns, completion_monotonic_ns, deadline_deviation_ns, reported_torch_state, status, error, thermal_state |
| `raw_signal.csv` | RX | One row per frame or drop event: test_id, event_type, frame_index, pts_seconds, arrival_monotonic_ns, relative_seconds, frame_interval_ms, roi_luma, background_luma, normalized_luma, threshold_low/high, optical_state, confidence, symbol_index, timing_gap, drop_reason, exposure_seconds, iso. Capped; overflow is reported |
| `decoded_bits.csv` | RX | test_id, bit_index, relative_seconds, physical_symbols, decoded_bit (empty for an erasure), classification, reference_index, reference_bit, comparison |
| `packet_results.csv` | RX, framed only | test_id, sequence, expected_count, arrival_seconds, payload_length, crc_valid, reference_match, duplicate, status, error. One row per planned packet (missing included) and per extra frame |
| `session.json` | app | Archive metadata |

`row_brightness.csv` from the pack's examples is **not** produced; see [DEVIATIONS.md](DEVIATIONS.md). CSV is RFC 4180 with CRLF line endings and quotes where needed. JSON keeps key order, and unknown values are `null`, never 0.
