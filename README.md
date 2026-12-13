# IPAD_BLUETOOTH_MIRACLE — iPad → BLE HID → Windows controller

I am building this because I want my iPad to become a programmable Windows input/control surface:
a standard Bluetooth HID keyboard + mouse/trackpad + gamepad (BLE HID over GATT) as far as any PC is
concerned, so Windows needs no companion software for core input.

**Immediate focus:**
- BLE HID keyboard + mouse + gamepad (HOGP) to Windows
- Unified **CONTROL** mode (trackpad + quick actions + More shortcuts / Extra keys / Text entry)
- **GAME** mode: coalesced raw touch, gyro aim, hybrid touch+gyro, and Screamer racing gamepad
- Direct Input — pass-through of a physical Windows keyboard/mouse connected to the iPad
- Optional local-network Windows foreground helper (`companion/WindowsForeground`) for automatic
  per-app CONTROL layouts (signalling only; carries no HID input)

## Origin
The codebase started from imported code from the open-source project
[jqssun/darwin-bt-remote](https://github.com/jqssun/darwin-bt-remote) — imported at upstream commit
`ad7a76ce6132254fbd6085af87cea8d10aa8a82d` (verified to exist on GitHub; the import is recorded in
this repo's baseline commit `95b69a1`). This repository was created independently — it is **not** a
GitHub fork. Upstream attribution and licensing (**AGPL-3.0-only**, see `LICENSE`) are preserved.

## Build path (no paid Apple Developer account)
Linux (`jarvis-v2`) / Windows dev host → `git push` (feature branch / PR) → GitHub Actions
(`.github/workflows/unsigned.yml` on `macos-latest`: xcodegen + Swift 6 unit tests + xcodebuild,
`CODE_SIGNING_ALLOWED=NO`) → unsigned `btr-remote-unsigned-ipa` artifact → install on the iPad via
SideStore/Sideloadly (re-signed locally with a free Apple ID).

## Currently implemented (CI-built; physical verification pending where noted)
- **BLE HID-over-GATT (HOGP) peripheral:** keyboard + mouse + consumer + Report ID 7 gamepad to
  Windows; auto-advertising on launch; BLE advertising recovery after Bluetooth power cycles (PR #22
  `d651414`, CI-built; physical verification pending)
- **Unified CONTROL mode (`GAME | CONTROL | TOUCH`):** single iPad surface combining trackpad
  gestures (move, tap = LMB, two-finger tap = RMB, two-finger move = scroll, 1-finger pan drag),
  always-visible quick actions, and mutually exclusive temporary panels (**More shortcuts** DECK,
  **Extra keys** custom keycaps + momentary Ctrl/Win/Alt/Shift + ALT+TAB/WIN+L + F1–F12, and
  **Text entry**; PR #17 `482155b`, CI-built; physical verification pending)
- **GAME mode:**
  - Coalesced raw touch sampling (`UIEvent.coalescedTouches(for:)`, no predicted touches) +
    developer performance metrics overlay
  - Gyro aim and Hybrid touch+gyro input sources (`SPEC.md` §5.1, PR #10 `c89997f`, CI-built;
    physical verification pending)
  - Screamer racing gamepad (`SPEC.md` §5.2, Report ID 7, screen-normal steering + recenter +
    floating RX drag + brake/gas + ability buttons; PR #23 `30ccaaa` & PR #25 `34bfea8`, CI-built
    through `e1edffa` run `47316052552`; physical verification pending)
- **Direct Input:** physical Windows keyboard/mouse connected to the iPad passes through to Windows;
  configurable release chord (`Ctrl+Alt+Backspace` default) — CI-built; physical verification pending
- **Optional Windows foreground helper (`companion/WindowsForeground`):** .NET 8 TLS+WSS local
  helper + iPad `BTRemote/WindowsForeground.swift` client for data-driven per-app CONTROL layouts
  (`SPEC.md` §7.2; .NET tests pass locally on Windows, iOS client CI-built; physical verification
  pending)
- **Verified on hardware (basic path only):** pairing, mouse move/tap/scroll, keyboard typing

## Current limitations (brief)
- Full physical acceptance (`SPEC.md` §9: modifier combos/lock-screen flow, Unified CONTROL, GAME
  gyro aim & metrics, Windows foreground helper, BLE advertising recovery, and Screamer racing
  gamepad) is **not yet physically verified** — CI proves compilation and unit tests only
- TOUCH mode (absolute digitizer) and native dictation RU/EN: not implemented
- Local Linux/Windows hosts lack Xcode/`swiftc`, so Swift build/test verification runs on macOS
  GitHub Actions; imported upstream extras (iPhone remote, macOS Bluetooth Classic backend, TV
  remote) are out of scope for this product

## Specification
Everything that is IMPLEMENTED / MEASURED / PLANNED / PARKED, the UX canon, and the acceptance
criteria live in the single canonical specification: [SPEC.md](SPEC.md).
