# UniXNU Tablet Keyboard 1.0.0

This source module targets the Xiaomi Pad 6S Pro 12.4 (sheng) and UniXNU macOS 27.3, build 26C5035r. It packages the V36 keyboard layout, cover detection, a paired Aqua agent and privileged HID service, and the sheng driver changes. The extracted agent uses bundle version 36.1.

[中文主页](../README.md) · [Dark layout](dark.png) · [Light layout](light.png) · [API examples](Status.md)

## Get the source

```sh
git clone https://github.com/mackereldace/unixnu-sheng-virtukeyboard.git
cd unixnu-sheng-virtukeyboard
shasum -a 256 -c SHA256SUMS
```

The repository contains source code for integration into an existing UniXNU build. It does not ship firmware or a boot image. The standalone module has passed host tests. A full device boot and touch validation of this version are still pending.

## Using the keyboard

With the cover detached, focus an editable control to bring the keyboard up. It closes on a confirmed blur or when the cover is reattached. Cross-app tracking requires Accessibility consent for the keyboard agent. The bottom-right button keeps the keyboard open when an app cannot report focus. Press × to return to automatic behavior. Hold Shift with one finger and type with another. Drag the middle of the top edge to move the panel, or drag either end to resize it.

## Read-only Swift package

Run `swift test` or `swift run unixnu-keyboard-status --once` from the module root. Use `--watch` for the first sample and hardware registration changes. The library product is `UniXNUKeyboardStatus`. It uses Foundation and IOKit. The Swift package has no third-party dependencies and needs no Accessibility permission. On an unsupported Mac, the cover state is `unknown`. HID registration does not indicate whether the panel is open. Caps Lock is sampled on hardware changes or explicit refresh.

## Integrate with a build

Use Python 3.11+, Git, Xcode with the macOS 27 SDK and a working pair of UniXNU checkouts. The instructions below assume sibling directories. Preflight builds the patches in scratch space. Apply writes only the listed source changes and saves a new backup. Verify checks that the source changes are present.

```sh
python3 integrate.py check --core ../UniXNU --board ../UniXNU-sheng
python3 integrate.py apply --core ../UniXNU --board ../UniXNU-sheng --backup ../keyboard-backup
python3 integrate.py verify --core ../UniXNU --board ../UniXNU-sheng
python3 tools/check.py --core ../UniXNU --board ../UniXNU-sheng
```

For physical cover detection alone use `--mode cover --board ../UniXNU-sheng`. This mode only changes three board files. Link the Swift package in your own application. Existing builds with the hotplug interface can use the library directly.

Rebuild the kernel and payload with your existing sheng toolchain. Keep your boot layout, Data binding and firmware. The module has no flashing or partition tools. Rebuild the app and service together so their signing identities match. Check the running target with `/bin/sh tools/device-status.sh`. If consent was granted after the keyboard started, use the permission recheck action in the bottom-right menu.

To undo changes run `python3 integrate.py rollback --core ../UniXNU --board ../UniXNU-sheng --backup ../keyboard-backup`. Use the same mode and backup as the original apply. The tool refuses to overwrite subsequent edits.

See [the reference commits](../NOTICE), [license](../LICENSE) and [verification notes](Verification.md).
