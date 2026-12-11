# OptiFlash — development handoff v1.1

Purpose: one native offline iPhone optical communicator, benchmark first, not a simulation. Target iPhone 16 Pro Max, iOS 18.2+ if feasible. This is a development specification and visual asset kit, NOT a compiled iOS project or measured hardware result.

## Read order for Claude Code
1. `CLAUDE_START_HERE.md` (scope and gate)
2. `docs/01_FUNCTIONAL_SPEC.md` (shared architecture and benchmark)
3. `design/VISUAL_AND_MOTION_CONTRACT.md` (binding asset fidelity and animations), `design/UI_SPEC.md` and `design/reference_index.jpg` (approved visual system; examine individual PNGs)
4. `protocol/WIRE_PROTOCOL.md`, `protocol/reference_codec.py`, `protocol/golden_vectors.json` (initial wire contract; Python is test-only)
5. `benchmark/EXPORT_SPEC.md`, `benchmark/TEST_MATRIX.csv` (measurements and test plan)
6. `docs/02_PHASE2.md`, `docs/03_ACCEPTANCE.md`, `docs/SOURCES.md` (future gates and test checklist)

The six full-size references are original approved concepts, not live UI assets. RX camera reference 03 supersedes every earlier RX render. Logs 05 is the recovered original. Numbers, sample text, time, device serial and indicators in these images are illustrative. Never ship them as real data. The two Image-mode layouts are defined textually, not approved rendered mockups. Correctness rules override visible inconsistencies in the screenshots. The six approved screenshots are the literal target appearance, not inspiration. Keep their design and correct only the explicitly documented engineering/UI states. The mandatory visual and motion contract applies to every addition and modification.

`assets/OptiFlash.xcassets` contains extracted brand artwork, sample materials and isolated rotary knob states with transparent backgrounds. Import image sets into your target catalog; do not render a screenshot as an app. Use native text, shapes, controls and accessibility. The optional provisional icon is not user-approved. No external assets, fonts, paid dependencies or network service required for app runtime.

Build/sign/install on two real phones before hardware testing. Free Xcode Personal Team is an option but profiles expire after seven days; compatible macOS/Xcode access is required for Apple's normal local workflow. This kit has not been compiled with Xcode and contains no iOS app binaries. The Python reference codec can be verified with `python3 protocol/reference_codec.py --check` from this folder.
