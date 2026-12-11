# Asset to component map

Every visual component is either one of the pack's supplied assets (`assets/OptiFlash.xcassets`, copied unchanged into `OptiFlash/Assets.xcassets`) or a native SwiftUI control styled from those assets' measured colours. No reference screenshot is used as UI. Colour tokens are in `OptiFlash/UI/Components/Theme.swift` (`OF`).

| Supplied asset | Used by | File |
|---|---|---|
| `BrandPlate` | `HeaderView` brand plate, multiply blend on the metal header | `UI/Components/ShellViews.swift` |
| `SilverMaterialSample` | `MetalSurface`, tiled brushed-silver base for the header, tab bar, dial panel, action bay and metal keys | `UI/Components/Surfaces.swift` |
| `NavyDisplaySample` | `NavyDisplaySurface`, the navy LCD panels (config, results, events, camera frame, logs) | `UI/Components/Surfaces.swift` |
| `IvoryMaterialSample` | `IvoryBackground`, app background with a tiled multiply texture | `UI/Components/Surfaces.swift` |
| `RotaryKnobTest` | Dial knob base, rotated about its pivot during movement | `UI/Components/ShellViews.swift` (`DialPanel`) |
| `RotaryKnobTX`, `RotaryKnobRX` (and `RotaryKnobTest`) | Endpoint artwork shown at rest for the selected detent | `ShellViews.swift` (`DialMode.endpointAsset`) |
| `provisional_icon.png` | `AppIcon` (1024 single-size). The pack labels it provisional | `Assets.xcassets/AppIcon.appiconset` |

Dial detent angles were measured from the cyan lamp centroid of the supplied knob images: TX −55°, TEST −2°, RX +52°. The code uses −53°, 0° and +54°.

Derived native components (all from `OF` tokens sampled from the assets and references):

| Component | Description | Screens |
|---|---|---|
| `NavyActionButtonStyle` / `ActionBay` | Navy pill START/STOP with a cyan rim and underglow, in a silver bay | TX, TEST, RX |
| `MetalKeyButtonStyle` | Raised silver keys that sink when pressed | Archive, Logs, Settings actions |
| `DisplayKeyButtonStyle` | Recessed keys on the navy display | Display panels |
| `SegmentedSelector` | Selection capsule on a silver track, using matchedGeometry | Encoding, pattern, filters, TX text/Morse/Image |
| `TabBarView` + `AppTab` | OPERATE / ARCHIVE / LOGS / SETTINGS with an animated indicator. No extra tabs | All |
| `DialPanel` + `DialArc` | Three-position TX/TEST/RX selector, status lamps and a cyan arc | Operate |
| `StatusLamp`, `StateChip`, `Screw` | Cyan illuminated lamps, state chips and panel screws | Shell, panels |
| `CameraPanel`, `ROIMarker`, `SignalTrace` | Live rear camera preview with a draggable ROI and a real luma trace | RX |
| `CommandTrace` | Real commanded ON/OFF timeline from the engine | TX, TEST |
| `ConfirmPanel`, `SafetySheet` | Safety confirmation and stop-and-switch confirmation | TEST, navigation |
| `GateNotice`, `ImageGatePanel` | Explains why Morse and Image are unavailable. Disabled, not inert | TX, RX |
| `TitlePlate`, `DisplaySectionHeader` | Engraved titles and LCD section headers | All screens |

Reference screens (`spec/references/`):
- 01_TX_Text maps to `TXView`.
- 02_TEST maps to `TestView`.
- 03_RX_Text_CAMERA maps to `RXView`, which is authoritative.
- 04_Archive maps to `ArchiveView`.
- 05_Logs maps to `LogsView`.
- 06_Settings maps to `SettingsView`.
