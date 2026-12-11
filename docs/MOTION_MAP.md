# Motion map

Tokens are in `OptiFlash/UI/Components/Theme.swift` (`Motion`, `Haptics`). Every animation is driven by real state: no fake activity, spinners or progress.

| Interaction | Animation | Reduce Motion | Code |
|---|---|---|---|
| Dial mode change (tap label, tap knob, drag, VoiceOver adjust) | Knob base rotates about its pivot to the detent with a critically damped spring (response 0.28 s). The endpoint artwork and lit lamp/arc appear when it settles | Snaps instantly to the detent | `ShellViews.swift` `DialPanel.rotate` |
| Dial drag | Knob follows the finger (0.6°/pt, clamped TX…RX). On release it springs to the nearest detent. If the request is refused (active session), it springs back | Snaps | `DialPanel.dragGesture` |
| Tab switch | Content crossfades with an 8 pt vertical offset (easeInOut 0.22 s). The tab indicator slides (easeOut 0.2 s) | Opacity only, or no animation | `RootView.swift`, `TabBarView` |
| Operate mode content (TX/TEST/RX) | Crossfade and offset (0.22 s) | Opacity only | `OperateView` |
| Segmented selection | Capsule slides via matchedGeometry (easeOut 0.2 s) | No animation | `SegmentedSelector` |
| List selection (Archive, Logs) | Highlight fades in (0.2 s) | No animation | `ArchiveView`, `LogsView` |
| Button press | Navy action: scale 0.98 with a dimmer rim and glow. Metal and display keys: scale 0.97 with the sunk surface (easeOut 0.12 s) | Scale and colour change without animation | `Controls.swift` |
| Confirm overlay | Fade (easeOut 0.18 s) | No animation | `RootView` |
| Progress | Real elapsed time from the TX engine's monotonic origin, or RX PTS; determinate `ProgressView` | Same | `TestView` |
| Signal and command traces | Redrawn from real samples and commands as they arrive | Same | `SharedPanels.swift` |

Haptics fire only on deliberate actions (mode commit, start, stop), and only when enabled in Settings.

**Hardware stop never waits for animation.** STOP calls `BenchmarkController.stop()` directly, which cancels the engine and turns the torch OFF synchronously under the command lock. A UI animation runs afterwards.
