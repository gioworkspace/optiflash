# Phase 2 plan (not implemented)

Phase 2 is gated on the user's real two-phone benchmark exports. The full plan is the pack's [spec/02_PHASE2.md](spec/02_PHASE2.md), and its acceptance criteria are in [spec/03_ACCEPTANCE.md](spec/03_ACCEPTANCE.md).

How Phase 1 prepares for it:
- **Morse.** The `GateNotice` placeholders in TX and RX become real controls. TX reuses `TransmitEngine` unchanged, with a Morse symbol plan (ITU-R M.1677 timing). RX reuses `LumaSampler` and `LevelClassifier`, with a new adaptive dot-estimation decoder alongside `SymbolClock`.
- **Image.** A local PhotosPicker image is quantised to a 2/4/8/16-colour RGB565 palette, packed MSB first, and the candidate codecs are compared by actual serialized size. A protocol v2 image header is frozen only after measurement. Its 120 s schedule is computed with `FitCalculator`-style exact counts, including all overhead.
- **Inputs needed first.** Achieved packet error rate, goodput and erasure rates per rate, line code, fps, distance and ambient light, plus thermal behaviour across three 120 s runs per candidate. Choose a rate only from conditions that were actually measured.
- **Not planned.** Network, radio, screen or audio transfer; AI; or any guarantee that a 32×32 image will fit.
