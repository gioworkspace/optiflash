# Visual verification: PENDING

The visual contract asks for real screenshots and a motion recording when the app can run. **None were made.** This project was written on a Linux host with no Xcode, simulator or iPhone, so the UI has never been rendered.

What was done:
- The six reference screens and every supplied asset were inspected.
- Knob detent angles were measured from the asset pixels.
- Colour tokens were sampled from the assets and references.
- The UI was written against those, using only supplied assets and native SwiftUI controls.

What you need to check on device:
1. Capture each screen (TX, TEST, RX with camera, Archive, Logs, Settings) and compare it side by side with `spec/references/`. Check spacing, type sizes, panel proportions, safe areas and 44 pt hit targets.
2. Check the knob registration: the base and endpoint artwork must line up at rest, and no jump should be visible when the spring settles.
3. Record the dial rotation, tab switches, segmented selection and button presses. Repeat with Settings › Accessibility › Motion › Reduce Motion on.
4. Check Dynamic Type at larger sizes, and VoiceOver on the dial (swipe up/down adjusts the mode).
5. Confirm that Morse and Image show the gate explanation, not an enabled control that does nothing.

Report any mismatches with screenshots, and they can be fixed in the next pass.
