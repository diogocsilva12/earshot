# AGENTS.md

## Project
Earshot is a macOS menu bar app (Swift 6, SwiftUI, no dependencies) that controls Redmi Buds 8 Pro.

## Architecture
- `Sources/EarshotCore`: protocol, settings, automation rules, commands. No Bluetooth or UI. Everything here has tests.
- `Sources/Earshot`: Bluetooth (IOBluetooth), sound devices (CoreAudio), menu and settings.
- `Sources/earshotctl`: command-line tool. It asks the app over a private socket, because only the app has the Bluetooth permission.

## Facts learned on real hardware (product 50E5, firmware 3.2.2.1)
- The buds accept one controller at a time, so the app releases the channel after each use.
- macOS never reports a refused channel. `BluetoothLink.open` treats 3 seconds of silence as a refusal.
- The buds announce "worn" on every connection. Reading in response to a notification causes an endless loop.
- Dimensional audio is written to `1D`, but this version reports it in the first byte of `36`. The Chinese version (`50E3`) uses `1D` for both.
- Bluetooth can stay connected after the sound part drops. Only a full reconnect brings it back.

## Rules
- Read every change back from the buds before showing it as done.
- Never play the find sound unless the buds report that neither is worn.
- No firmware updates.
- Links (`earshot://`) can come from web pages, so they must not reach lasting settings.

## Workflow
1. Change the code and its tests.
2. Run `./scripts/test.sh`.
3. Run `./scripts/build-app.sh` and check the change on real buds.
4. To release, push a tag such as `v1.2.3`. GitHub tests, builds and publishes `Earshot.dmg`.

The logo is `assets/logo.svg`. After changing it, run `swift scripts/make-icon.swift`.
