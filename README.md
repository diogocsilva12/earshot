![Earshot: the menu and settings that control Redmi Buds 8 Pro from a Mac](assets/board.png)

Earshot is a macOS menu bar app that brings Redmi Buds 8 Pro to your Mac and controls them there.

[![Switching the buds to the Mac, then changing noise cancellation, transparency, the equalizer and gestures](assets/demo.webp)](https://github.com/diogocsilva12/earshot/blob/main/assets/demo.mp4)

<p align="center"><sub>Click it for the full-size video. The screens are the app's own. The switch is sped up: it takes two to three seconds.</sub></p>

## Features

- **Switching:** one button or shortcut moves the buds here from your iPhone. It can also happen by itself when the Mac starts playing.
- **Noise control:** noise cancellation with 20 strengths, smart mode, three transparency levels, off.
- **Earbud settings:** gestures, 10-band equalizer, dimensional audio, adaptive sound, low latency, in-ear detection, dual connection, automatic answering, ear tip fit test, find earphones.
- **Automation:** transparency during calls, sound profiles, and rules by app, Wi-Fi network or time.
- **Protection:** keeps the Mac's microphone so the buds stay in high quality, and warns about low or uneven batteries.

Earshot is unofficial and not connected to Xiaomi. It was tested with the global version of the buds, firmware 3.2.2.1. It cannot update their firmware.

## Install

You need macOS 14.2 or later, and the buds paired with your Mac.

### Download

For Macs with Apple silicon:

1. Download [**Earshot.dmg**](https://github.com/diogocsilva12/earshot/releases/latest/download/Earshot.dmg), open it, and drag Earshot onto Applications.
2. Open Earshot from Applications. macOS blocks it the first time, because the app is not notarized by Apple.
3. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**.
4. Allow Bluetooth when macOS asks. It asks again after each update.

### Build from source

This needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/diogocsilva12/earshot.git
cd earshot
./scripts/build-app.sh
ditto build/Earshot.app /Applications/Earshot.app
```

## Shortcuts and scripts

`⌃⌥⌘M` switches the buds to this Mac and `⌃⌥⌘N` goes to the next noise mode. You can change both in Settings.

The command-line tool talks to the running app:

```bash
/Applications/Earshot.app/Contents/Helpers/earshot help
```

The Shortcuts app can run that tool, or open links such as `earshot://use`, `earshot://anc/15` and `earshot://profile/Focus`.

## When the buds refuse the connection

They accept one controlling app at a time. Quit the Xiaomi Earbuds app on the phone. If that is not enough, put both buds in the case, close it for 5 seconds and try again.

The app records what it did and why:

```bash
log show --last 10m --predicate 'subsystem == "local.earshot.Earshot"'
```

## Contributing

Fork the repository, make your change on a branch, run `./scripts/test.sh`, and open a pull request. Every change needs the owner's approval.

## Credits

Written from scratch using the protocol notes published by
[Redmi Buds Bar](https://github.com/robin-liquidium/redmi-buds-bar),
[xiaomi-earbuds](https://github.com/LiemFrans/xiaomi-earbuds) and
[Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge).

## License

[MIT](LICENSE)
