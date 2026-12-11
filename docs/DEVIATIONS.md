# Intentional deviations from the pack

Each item below differs from a reference image or spec line on purpose, for the reason given. Everything else follows the pack.

| # | Reference / spec | Implementation | Reason |
|---|---|---|---|
| 1 | Header shows a serial-style unit number | A random 4-digit local **unit ID**, generated once and stored in settings | iOS gives apps no hardware serial, and the brief forbids fabricated values. Settings explains this |
| 2 | Reference shows a fixed "Low" torch label | **Torch level menu**: 2, 5, 10, 25, 50, 100%. Default **5%** | `setTorchModeOn(level:)` takes a real fraction. The spec asks for the lowest practical fixed level, so a measurable value is shown and recorded in the manifest |
| 3 | Reference results show "Sync quality", "SNR" and a PASS badge | Not shown. Results show measured counts and ratios only (packets correct / planned, substitutions, erasures, goodput, ON/OFF levels) | Those references are illustrative. There is no defined, honest formula for "sync quality", and a pass threshold was never specified. Showing them would invent values |
| 4 | Logs filter "Errors" | Labelled **ISSUES**: errors plus warnings | Warnings (dropped frames, deadline misses, thermal) are what trials need to see. The ALL filter is unchanged |
| 5 | Logs counters with success percentage | Counters of real **events by severity and role** | The UI spec says to avoid generic success rates. Packet-level rates are in each session's results, with the correct denominators |
| 6 | `row_brightness.csv` (optional) | **Not produced** | Optional in EXPORT_SPEC. The receiver measures the ROI mean per frame, not per row, so row data would be reconstructed rather than measured |
| 7 | Morse and Image modes | **Gated**: shown with an explanation, not enabled | Required by the brief: Phase 2 only, after benchmark review |
| 8 | TX starts on START | Symbol 0 is scheduled **1 s after START**, and the lead-in is logged | Gives the engine a stable monotonic origin, and gives the user a moment before the first flash. It is counted outside the configured duration |
| 9 | ROI conversion via Apple's API | The Core `PreviewGeometry` maps the ROI; `captureDevicePointConverted` is a logged **cross-check** | The Core mapping is unit-testable on any platform, and the discrepancy is visible in the event log on device |
| 10 | Approved app icon | Uses the pack's **provisional** icon | It is the only icon supplied. Settings states that it is provisional |
| 11 | Camera exposure | Two choices: **auto, locked at start** (default) or **custom short** (shown only if the device supports custom exposure) | The UI spec says to show exposure control only where supported. Locking avoids auto-exposure fighting the flashing torch |
| 12 | Bundle identifier | Placeholder `com.example.optiflash.CHANGEME` and no team | The developer's identifiers are unknown. See the README signing steps |
