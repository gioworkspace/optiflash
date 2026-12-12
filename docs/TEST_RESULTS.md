# Test results

Host: Linux x86_64 container, Python 3.13. **No Xcode, no Swift compiler, no iOS SDK, no simulator, no iPhone.** Downloading a Swift toolchain from download.swift.org was blocked (HTTP 403), so no Swift code was compiled or executed.

## What ran, and the exact output

The syntax check uses `tree-sitter` 0.27.0 and `tree-sitter-swift` 0.7.4 from PyPI. It only checks that each file parses; it does not type-check. It was confirmed to flag deliberately broken Swift.

The receiver model is a line-for-line Python mirror of `LevelClassifier`, `SymbolClock` and `StreamDecoder`. It feeds them synthetic PTS-stamped luma (jitter, dropped frames, clock drift, blocked path). These are software checks of the algorithm only, not hardware results.

```
$ python3 -I <pack>/protocol/reference_codec.py --check
PASS: reference CRC, PRBS, line coding, frames, corruption rejection, index packing, fit and fixtures (software only).
exit 0

$ cmp <pack>/protocol/golden_vectors.json Packages/OptiFlashCore/Tests/OptiFlashCoreTests/Fixtures/golden_vectors.json
identical (exit 0)

$ python3 -I tools/swift_syntax_check.py OptiFlash Packages
checked 48 files, 0 with parse errors
exit 0

$ python3 -I tools/receiver_model.py
PASS clean framed NRZ 10/s @60fps :: correct 2/2, wrong/crc/erasure (0, 0, 0)
PASS clean framed Manchester 20/s @120fps :: correct 3/3, (0, 0, 0)
PASS unknown payload decoded, mismatch flagged :: correct 0, wrong 2
PASS blocked path: no acquisition, no packets :: acq False, (0, 0, 0, 0)
PASS jitter+drops+1% drift 10/s @60fps :: correct 2/2, (0, 0, 0)
PASS long runs 20/s, 1.5% drift @120fps :: subs 0/528 decided of 528
PASS PRBS Manchester raw 10/s @60fps :: subs 0, decided 224/224
PASS undersampled 100/s @30fps -> erasures, not invented :: decided 0/1428
INFO framed NRZ 40/s @240fps (synthetic): correct 4/4 other (0, 0, 0)
INFO framed NRZ 60/s @240fps (synthetic): correct 6/6 other (0, 0, 0)
INFO framed NRZ 100/s @240fps (synthetic): correct 11/11 other (0, 0, 0)
INFO framed NRZ 40/s @120fps (synthetic): correct 4/4 other (0, 0, 0)
INFO framed NRZ 20/s @60fps (synthetic): correct 2/2 other (0, 0, 0)
PASS framed NRZ 100/s @240fps (2.4 samples/symbol) :: correct 11/11
PASS long runs 40/s, 2.5% drift @240fps :: subs 0/1128 of 1128
exit 0
```

One real failure was found and fixed this way. At 100 sym/s and 240 fps (2.4 samples per symbol), only 1 of 11 packets decoded at first, because the period estimates from short spans were noisy. Period refinement now uses baselines of at least 16 slots, in both the Swift code and the model, and the same case decodes 11/11.

## Written but not executed

`swift test --package-path Packages/OptiFlashCore` runs 48 XCTests in 4 files. **None have been run.**

| File | Tests | Covers |
|---|---|---|
| `ProtocolTests.swift` | 12 | CRC check value, PRBS / frames / line codes / bit order / fit against `golden_vectors.json`, invalid Manchester as erasure, raw fit blocking, round trip and corruption rejection, header validation, reference plan layout, decoder never receives the seed, session tag |
| `ReceiverTests.swift` | 15 | Synthetic camera (tests only): clean NRZ and Manchester, unknown payload decoded and mismatch flagged, blocked path gives all packets missing, jitter/drops/drift, 2.4 samples/symbol, long runs with drift, PRBS BER, undersampling gives erasures, clipped and ambiguous levels give UNKNOWN, sync word inside a payload, erased symbol not guessed, duplicates and out-of-range, monitor mode records nothing |
| `GeometryAndExportTests.swift` | 12 | Portrait centre and corners, aspect-fill crop, all rotations and mirroring round trip, ROI scale, zoom invariance, luma with stride and ring, video-range normalisation, ROI outside the buffer, CSV escaping, explicit JSON nulls, incomplete RX run exports all files, TX export has no RX metrics |
| `TransmitEngineTests.swift` | 9 | Mock torch and virtual clock: only transitions commanded and ends OFF, thermal stop forces OFF, torch unavailable, repeated errors abort, overdue command not replayed, prepare failure leaves OFF, cancel from another thread never allows a later ON, state machine, safety blockers |

## Not run at all

- App target build (Xcode).
- UI rendering, screenshots and motion recording. See [VISUAL_VERIFICATION.md](VISUAL_VERIFICATION.md).
- Any camera or torch behaviour, and any two-phone optical trial. No optical rate has been measured.

## Update: macOS CI results (2026-12-11)

The project is now built and tested on GitHub Actions (macOS 26 Intel runner, Xcode 26.6, Swift 6.3.3 in Swift 5 mode):

- **Core tests:** 48 of 48 pass with `swift test` on macOS and with `xcodebuild test` on the iOS Simulator. The first run had 1 failure: the cancel-race stress test at 100 sym/s, where the engine correctly self-aborted on deadline overrun on the loaded CI machine before the test's cancel. That test now runs at 40 sym/s and accepts a self-abort, while still asserting that no ON follows a cancel and that the final command is OFF.
- **App build:** the simulator and the unsigned iPhone Release build both succeed with zero Swift warnings.
- **Launch:** all 6 screens launch and render in the simulator without crashing (screenshots on the `ci-screenshots` branch).
- **UI tests:** 7 of 7 XCUITests pass (`OptiFlashUITests/`).

Hardware (torch, camera, two-phone optical path) is still untested.
