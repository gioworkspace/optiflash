# Acceptance and handoff

## Phase 1 software checks
- [ ] Build native iOS target with explicit deployment target, no network dependency; if no Xcode, report build unverified and provide reproducible project/install steps.
- [ ] Swift tests match golden vectors for PRBS, CRC, bit order, NRZ/Manchester, packet fields, size-fit; corrupt/truncated/duplicate/missing packet cases; unknown payload decoding independent of verifier.
- [ ] Synthetic timestamp cases (irregular frames, drops, jitter, clipped signals, ambiguous states, long runs, phase drift, invalid Manchester), used only in tests, never runtime results.
- [ ] Test ROI preview-to-buffer transforms for portrait aspect-fill, zoom, crop, rotation; check UI hit regions.
- [ ] Verify safety state machine with mocked hardware, cancellation races, background, thermal and stop; no post-stop ON commands. Test no duration fit and unavailable torch/camera.
- [ ] Verify counters and missing denominators, TX/RX clock-domain separation, no CRC-as-FEC, no fabricated values. CSV escaping and JSON nulls. Export incomplete runs and multiple files.
- [ ] UI references: native safe areas, correct dial state, 44pt targets, text/editor size, accessibility, actual data, no extra tabs; disabled Phase 2 features explained. No hardcoded sample log entries.
- [ ] Physical tests pending until installed on both phones. Explicitly distinguish what was run vs written. No guarantees of optical rate.

- [ ] All implemented UI matches approved reference appearance; no generic replacement or unrelated asset pack. Every new component derives from supplied assets; asset/component mapping supplied.
- [ ] Actual dial rotation, animated tab and mode transitions, tactile button feedback, selection/controls, real progress and Reduce Motion behavior implemented according to `design/VISUAL_AND_MOTION_CONTRACT.md`. Hardware stop never waits for animation; no fake activity. Capture actual screenshots and motion recording if runnable; otherwise flag verification pending.

## Hardware checks (user performs)
- [ ] Two devices installed, permissions, app usable offline. Shield/ventilate, start lowest practical brightness and conservative rate.
- [ ] Receiver starts first; align live ROI. Match test ID/seed/rate/encoding/duration. Record model and direction.
- [ ] Actual received data changes with physical light; cover optical path (without blocking ventilation) as negative control, no successful packets expected. Disconnect network; optical transfer still works.
- [ ] Short trials and baseline raw patterns. Export both roles. Verify actual trace against command log, not expected reconstruction.
- [ ] Framed trial with deliberately different payload seed: independent decoder still parses unknown payload; verifier flags mismatch. No data completion if signal blocked.
- [ ] Three 120s sustained runs per candidate; thermal/camera interruption, real stop, observed error counts and durations. Retest distance/ambient and reverse roles. Export files.
- [ ] Send exported JSON/CSVs to ChatGPT and Claude for analysis before Phase 2. Record proven conditions, not universal guarantees.

## Phase 2 acceptance (future)
Actual camera decodes standard Morse; timing checked; TX completion does not imply delivery. On two devices in airplane mode with Wi-Fi/Bluetooth off, select local photo; emitted bits alone reconstruct same serialized representation with verified full-image integrity. Sender and receiver compare hashes offline after test. No optical path -> no successful transfer; corrupt packet rejected; no fake progress or invented pixels; 120s schedule including overhead, actual observed duration logged. Archive local, delete/clear confirm, replay loads draft only. If no reliable rate supports image goal, report limitation and retain calibration functionality.
