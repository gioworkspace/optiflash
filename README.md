# OptiFlash: Phase 1 (optical benchmark)

OptiFlash is a native Swift/SwiftUI iPhone app that measures how well one iPhone's rear torch, switched ON/OFF, can carry data to another iPhone's rear camera. Phase 1 is only the benchmark: real TX and RX roles, NRZ and Manchester line codes, versioned CRC-protected packets, and a deterministic verifier with exports. Morse and Image are visible in the shell but gated until real hardware results have been reviewed.

## Build status: read this first

**This project has not been compiled.** It was written on a Linux host with no Xcode, no Swift compiler and no iOS SDK. download.swift.org was blocked from that host, so even the Core package could not be compiled there. It has also never run on a simulator or an iPhone, and nothing in this folder claims otherwise.

Here is what actually ran on that host. Full outputs are in [docs/TEST_RESULTS.md](docs/TEST_RESULTS.md).

| Check | Command | Result |
|---|---|---|
| Pack reference codec self-check | `python3 -I <pack>/protocol/reference_codec.py --check` | PASS |
| Fixture identical to pack | `cmp` of `golden_vectors.json` | identical |
| Swift syntax parse (tree-sitter, **not** a compile) | `python3 -I tools/swift_syntax_check.py OptiFlash Packages` | 48 files, 0 parse errors |
| Python mirror of the receiver algorithms (synthetic signals) | `python3 -I tools/receiver_model.py` | 10 PASS cases, 5 INFO cases all decoded |
| Swift XCTest suite (48 tests) | `swift test --package-path Packages/OptiFlashCore` | **Written, not executed** |
| App build | Xcode | **Not built** |
| Hardware | two iPhones | **Not tested** |

Expect some first-build compile errors. The code was reviewed by hand for common Swift 5/Xcode 16 problems, but only a real compiler can confirm it. Fix any errors before the hardware trials, then run the Core tests.

## Requirements

- A Mac with **Xcode 16.2 or later**, which includes the iOS 18.2 SDK. The project uses Xcode 16 synchronized folders (objectVersion 77).
- Two iPhones with a rear torch, on **iOS 18.2 or later**. The brief targets iPhone 16 Pro Max, but any compatible iPhone works.
- An Apple Account. A free Personal Team is enough.
- No network access, packages or API keys at runtime. The only dependency is the local `Packages/OptiFlashCore` package.

## Step 1: Run the Core tests on the Mac (no iPhone needed)

```sh
cd OptiFlash
swift test --package-path Packages/OptiFlashCore
```

You can also open the project in Xcode, select the `OptiFlashCore` package scheme and press ⌘U. These tests cover golden vectors, the decoder, synthetic camera timing, ROI geometry, export formatting, and TX engine safety with a mock torch. Fix anything that fails before moving on.

## Step 2: Sign and install on two iPhones

1. Open `OptiFlash.xcodeproj` in Xcode.
2. Select the **OptiFlash** target, then open **Signing & Capabilities**.
3. Tick **Automatically manage signing**. Under **Team**, choose your team, or add your Apple Account under Xcode › Settings › Accounts and pick its **Personal Team**.
4. Change **Bundle Identifier** from the placeholder `com.example.optiflash.CHANGEME` to something unique, such as `com.yourname.optiflash`.
5. Connect the first iPhone by cable and unlock it. If prompted, tap **Trust This Computer**.
6. On the iPhone, enable **Developer Mode** under Settings › Privacy & Security › Developer Mode. The phone restarts and asks you to confirm.
7. Choose the iPhone as the run destination and press **Run** (⌘R).
8. With a Personal Team, the first launch is blocked until you trust the developer on the phone: Settings › General › VPN & Device Management › your Apple Account › Trust.
9. Repeat steps 5–8 for the second iPhone.
10. On first use of RX, allow camera access. The app requests no other permissions.

**Personal Team limits.** Apps signed with a free Personal Team expire after **7 days**. After that, the app will not launch until you reconnect the phone and press Run again. Your session files survive a reinstall as long as you do not delete the app. A paid Apple Developer Program team extends the profile to one year.

## Step 3: Run the hardware trials

Follow the "Hardware checks" in [docs/spec/03_ACCEPTANCE.md](docs/spec/03_ACCEPTANCE.md). In short:

1. Shield the light path and keep it ventilated. Start with the **5%** torch level (the default) and a slow rate such as 10 sym/s.
2. Turn the dial to **RX** on the receiver. Match the test ID, seed, rate, encoding, pattern and duration to the transmitter's. Align the ROI on the torch, then press START. **Always start the receiver first.**
3. Turn the dial to **TX** on the transmitter. Confirm the safety prompt, which is required for every TX session, then press START. The TX does not start flashing until 1 s after you confirm.
4. Run a negative control by covering the path. You should get no packets, and every planned packet should be counted missing.
5. Export both roles with the share button in Archive. Send the folders back for analysis before Phase 2.

TX stops on its own if the app goes to the background, the thermal state becomes serious or critical, the torch becomes unavailable, the session is interrupted, or the scheduled end is reached. It never resumes automatically.

## Project layout

```
OptiFlash.xcodeproj/                 Xcode 16 project (iOS 18.2, iPhone, portrait, Swift 5)
OptiFlash/                           App target (synchronized folder)
  App/        OptiFlashApp, AppModel (navigation/drafts), BenchmarkController (sessions, export)
  Hardware/   AVTorchDriver, CameraController (formats, ROI, exposure lock), DeviceInfo
  Storage/    Stores.swift: sessions, event log, settings
  UI/Components/  Theme, Surfaces, Controls, ShellViews (header, tabs, dial), CameraPreview, SharedPanels
  UI/Screens/     Root/Operate, TX, TEST, RX, Archive, Logs, Settings
  Assets.xcassets  Supplied pack assets plus provisional AppIcon
Packages/OptiFlashCore/              Reusable core (Foundation + Dispatch only; no UIKit/AVFoundation)
  Sources/OptiFlashCore/
    Protocol/     CRC16, XorShift32 PRBS, bit order, NRZ/Manchester, wire layout, frames, fit
    Benchmark/    TestConfiguration, ReferencePlan, BenchmarkVerifier
    Receiver/     LumaSampler, PreviewGeometry, LevelClassifier, SymbolClock, StreamDecoder, ReceiverPipeline
    Transmitter/  TransmitEngine (deadline scheduler, cancel/thermal/torch safety)
    Session/      Session state machine and SafetyPolicy
    Export/       JSONValue (ordered, explicit nulls), CSV (RFC 4180), BenchmarkExport
  Tests/OptiFlashCoreTests/  48 XCTests + Fixtures/golden_vectors.json (copied from the pack)
tools/
  swift_syntax_check.py   tree-sitter syntax-only check used on the Linux host
  receiver_model.py       Python mirror of classifier/clock/decoder with synthetic signals
docs/
  PROTOCOL_AND_MEASUREMENT.md, ASSET_COMPONENT_MAP.md, MOTION_MAP.md,
  VISUAL_VERIFICATION.md, TEST_RESULTS.md, DEVIATIONS.md, PHASE2_PLAN.md
  spec/   Copies of the pack's specs and the six reference screens
```

On-device data locations:
- Sessions: `Application Support/OptiFlash/Sessions/<session-id>/`, which holds the export files plus `session.json`.
- Event log: `Application Support/OptiFlash/events.jsonl`. It is capped at 5,000 events and can be exported as CSV from Logs.
- Share copies are staged in the app's temporary folder.

## Documentation

- [docs/PROTOCOL_AND_MEASUREMENT.md](docs/PROTOCOL_AND_MEASUREMENT.md): wire format, receiver pipeline, clock domains, metric definitions and export files.
- [docs/TEST_RESULTS.md](docs/TEST_RESULTS.md): exact commands and outputs, and what was run versus only written.
- [docs/DEVIATIONS.md](docs/DEVIATIONS.md): intentional deviations from the pack, with reasons.
- [docs/ASSET_COMPONENT_MAP.md](docs/ASSET_COMPONENT_MAP.md) and [docs/MOTION_MAP.md](docs/MOTION_MAP.md): the visual contract mapping.
- [docs/VISUAL_VERIFICATION.md](docs/VISUAL_VERIFICATION.md): **pending**. No screenshots or recordings were possible on this host.
- [docs/PHASE2_PLAN.md](docs/PHASE2_PLAN.md): Morse and Image. Not implemented.

## Known blockers and risks

- **Build unverified.** There may be compile errors that need fixing in Xcode first.
- **Unit tests unexecuted.** The Python model checked the algorithms, but the Swift code itself has not run.
- **Visual match unverified.** Spacing, font sizes and the dial's art registration must be checked on device against `docs/spec/references/`.
- **Camera behaviour is device-specific.** Available frame rates, the custom exposure range, and torch-on latency vary by model and iOS version. The app reads these at runtime and records them in `manifest.json`. It does not assume 240 fps.
- **No rate is promised.** High rates may only produce erasures. That is the correct, honest result, and the receiver never guesses a symbol.
- **Bundle ID placeholder and empty team.** You must set both before installing.
