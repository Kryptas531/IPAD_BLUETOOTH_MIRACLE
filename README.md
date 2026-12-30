# IPAD_BLUETOOTH_MIRACLE — iPad → BLE HID → Windows controller

I am building this because I want my iPad to become a programmable Windows input/control surface:
a standard Bluetooth HID keyboard + mouse/trackpad (BLE HID over GATT) as far as any PC is
concerned, so Windows needs no companion software for basic control.

**Immediate focus:**
- BLE HID keyboard + mouse (HOGP) to Windows
- Trackpad and game (high-rate raw touch) input
- Direct Input — pass-through of a physical Windows keyboard/mouse connected to the iPad
- Windows controls (Ctrl / Win / Alt / Shift, extended keys) and a control DECK (Windows shortcuts,
  navigation, F1–F12)

## Origin
The codebase started from imported code from the open-source project
[jqssun/darwin-bt-remote](https://github.com/jqssun/darwin-bt-remote) — imported at upstream commit
`ad7a76ce6132254fbd6085af87cea8d10aa8a82d` (verified to exist on GitHub; the import is recorded in
this repo's baseline commit `95b69a1`). This repository was created independently — it is **not** a
GitHub fork. Upstream attribution and licensing (**AGPL-3.0-only**, see `LICENSE`) are preserved.

## Build path (no paid Apple Developer account)
Windows → git push → GitHub Actions (macOS runner: xcodegen + xcodebuild, `CODE_SIGNING_ALLOWED=NO`)
→ unsigned `btr-remote-unsigned-ipa` artifact → install on the iPad via SideStore/Sideloadly
(re-signed locally with a free Apple ID).

## Currently implemented
- BLE HID-over-GATT (HOGP) peripheral: keyboard + mouse + consumer reports to Windows; auto-
  advertising on launch; visible Bluetooth connection state
- Mouse: relative move, tap = left click, two-finger tap = right click, two-finger move = scroll,
  drag (1-finger pan)
- Keyboard: typing via the input field; keycaps Ctrl / Win / Alt / Shift behave as momentary
  hold-to-combo modifiers (short tap = full press+release, so a short Win tap opens Start);
  dedicated combined keycaps ALT+TAB / WIN+L in the temporary keyboard overlay (built in
  `dbe36ab`, CI green — physical verification pending); extended keys +
  temporary F1–F12 grid
- Direct Input: a physical Windows keyboard/mouse connected to the iPad passes through to Windows;
  release chord Ctrl+Alt+Backspace (configurable) — implemented in code; not yet physically tested
- GAME mode: coalesced raw touch sampling (`UIEvent.coalescedTouches(for:)`, no predicted
  touches); performance metrics overlay (hidden by default)
- DECK: Windows shortcuts + navigation + F-keys (page 2)
- Verified on hardware (basic path only): pairing, mouse move/tap/scroll, typing

## WF2 Derby Deck (native iPad, physical acceptance pending)

In landscape, open **GAME → WF2** (tap the GAME chrome reveal control if needed). The deck
opens in **Analog** with Paddles selected. Choose **H-Pattern** for direct gear selection.
Menu releases the controls, shows both HID subscriptions, and lets you explicitly select
**Keyboard (digital)**. It never switches modes or binds controls for you.

1. **Windows first:** Run `joy.cpl` → select the iPad joystick → **Properties / Test**.
   In Analog mode, check left/right steering, gradual travel and simultaneous brake/throttle,
   and check all six buttons below. Hold and release buttons together with the pedals. A green
   gamepad status means subscription, not that Windows or WF2 processed a report. If no controller
   is listed, check pairing and the gamepad subscription; a keyboard-only pairing is not Analog.
   **If Windows still shows only three buttons after updating**, it may have cached the old HID
   map. Remove the paired BTRemote device in Windows Bluetooth settings, pair it again, and
   recheck `joy.cpl` before binding.
2. **WF2 → Controls:** select the iPad controller for Analog axes/buttons if the title shows it.
   Clear conflicting bindings as appropriate and capture each by operating just that control:

   | Action | Analog | Keyboard (digital) |
   | --- | --- | --- |
   | Steer left/right | X / LX, signed | A / D (at 12% steering) |
   | Brake / throttle | Z / LT and Rz / RT, independent | S / W (at 25% pedal) |
   | Handbrake (B) / RESET / clutch | HID buttons 1 / 2 / 3, respectively | Space / R / C |
   | Rear view (A), both layouts | HID button 4 | Disabled (no key) |
   | Paddles: shift down (X −) / up (Y +) | HID buttons 5 / 6; no parallel Q / E | Q / E |
   | Direct gears 1–6 / reverse | 1–6 / V via keyboard, held at the detent | Same |
   | Neutral | Clears the held gear; also sends N while touched if Neutral can be bound | Same |

   These are transmitted inputs, **not verified WF2 defaults**. Windows may use different
   axis labels; identify each by moving only that control. Hold RESET for 0.7 s to bind it.
   Paddles in Analog work without a keyboard subscription. H-Pattern gears still need a
   keyboard subscription on the same host. If direct gear actions aren't exposed, use Paddles.
   With Keyboard mode, verify key presses
   and releases in a key tester before binding; then check that the game recognizes multiple
   keys together. It is digital even though the on-screen control levels remain analog.
3. **In-game or streamed:** verify with the game focused and any remote-play client in the
   path. This app is a Bluetooth HID joystick, not an Xbox/XInput bridge. If the client or
   title ignores this joystick or disallows mixed joystick/keyboard input, explicitly try
   **Menu → Keyboard (digital)** and rebind in WF2. If input works in Windows but not the game,
   record the working axes/keys and the selected in-game device/profile. Do not infer a mapping
   from the device name or from the link badge.

WF2 telemetry is not connected; speed, actual gear and RPM remain dashes, and shift LEDs remain
unlit. The H-gate highlight only shows the deck selection. Steering and pedal levels are live
local input indicators, not telemetry.

## Current limitations (brief)
- The Win-key fix (`0bccedc`) + modifier hold / combined-keycap fix (`dbe36ab`) are built
  and CI-green (run `35652625241`), but physical acceptance (Win tap → Start; hold Alt +
  press Tab; ALT+TAB / WIN+L keycaps; lock-screen flow; GAME metrics) is **not yet
  verified** — needs the user's iPad + Windows session (see `SPEC.md` §9/§10)
- TOUCH mode (absolute digitizer), gyro aim and native dictation: not implemented
- Compilation of any newer Swift edits is unverified without a new CI run (no Xcode on the dev
  machine); some imported upstream features (iPhone remote, macOS Bluetooth Classic backend, TV
  remote) are out of scope for this product

## Specification
Everything that is IMPLEMENTED / MEASURED / PLANNED / PARKED, the UX canon and the acceptance
criteria live in the single canonical specification: [SPEC.md](SPEC.md).
