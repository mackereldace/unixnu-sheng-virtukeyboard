#!/usr/bin/env python3
"""Create a reproducible source archive from the explicit release allowlist."""
from pathlib import Path
import argparse
import hashlib
import re
import stat
import zipfile

ROOT = Path(__file__).resolve().parents[1]
NAME = 'UniXNU-TabletKeyboard'
VERSION = '1.0.0'
MANIFEST = 'SHA256SUMS'
FILES = """
.gitignore
Examples/KeyboardStatus/KeyboardStatusCLI.swift
Integration/patches/cover-device.patch
Integration/patches/cover-link.patch
Integration/patches/cover-status.patch
Integration/patches/enable.patch
Integration/patches/hid-build.patch
Integration/patches/hid-probe.patch
Integration/patches/hid-status.patch
Integration/patches/hid-test.patch
Integration/patches/runtime-addon.patch
Integration/patches/runtime-request.patch
Integration/sheng/package/ShengVirtualHid.cpp
Integration/sheng/package/tests/virtual_keyboard_host.cpp
Integration/v36-files.json
LICENSE
NOTICE
Package.swift
README.md
Runtime/Agent.swift
Runtime/CoverPolicy.swift
Runtime/FocusReceiver.swift
Runtime/FocusWork.swift
Runtime/HIDService.swift
Runtime/KeySurface.swift
Runtime/KeyboardGeometry.swift
Runtime/KeyboardView.swift
Runtime/Protocol.swift
Runtime/Sources.swift
Runtime/Status/KeyboardStatus.swift
Runtime/Status/Visibility.swift
Runtime/TextFocus.swift
Runtime/TouchState.swift
Runtime/build.py
Runtime/tests/FocusIPC.swift
Runtime/tests/FocusWorkTests.swift
Runtime/tests/PolicyTests.swift
Runtime/tests/SurfaceMouseTests.swift
Runtime/tests/TouchTests.swift
Runtime/tests/check-focus-ipc.py
Tests/KeyboardStatusTests/KeyboardStatusTests.swift
Tests/MockHID/IOKit/IOBufferMemoryDescriptor.h
Tests/MockHID/IOKit/IOCommandGate.h
Tests/MockHID/IOKit/IOWorkLoop.h
Tests/MockHID/IOKit/hid/IOHIDDevice.h
Tests/MockHID/MockHid.h
Tests/MockHID/kern/clock.h
Tests/MockHID/libkern/c++/OSNumber.h
Tests/MockHID/libkern/c++/OSString.h
docs/English.md
docs/Integration.md
docs/Status.md
docs/Verification.md
docs/dark.png
docs/light.png
integrate.py
tools/check.py
tools/device-status.sh
tools/package.py
tools/test_integration.py
""".split()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_sources():
    files = {}
    for name in sorted(FILES):
        p = ROOT / name
        if p.is_symlink() or not p.resolve().is_relative_to(ROOT) or not p.is_file():
            raise SystemExit('Bad release entry: ' + name)
        data = p.read_bytes()
        if p.suffix != '.png':
            text = data.decode('utf-8')
            if re.search(r'/(?:Users|Volumes|private/tmp)/|-----BEGIN [A-Z ]*PRIVATE KEY-----', text):
                raise SystemExit('Check local information: ' + name)
            if p.suffix == '.md':
                for link in re.findall(r'\]\(([^)]+)\)', text):
                    if link.startswith('https://'):
                        continue
                    dest = (p.parent / link).resolve()
                    if not dest.is_relative_to(ROOT) or not dest.exists():
                        raise SystemExit('Broken link: ' + link)
        elif not data.startswith(b'\x89PNG\r\n\x1a\n'):
            raise SystemExit('Expected PNG: ' + name)
        files[name] = data
    hashes = ''.join(f'{sha(data)}  {name}\n' for name, data in files.items()).encode()
    files[MANIFEST] = hashes
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT.parent, help='destination directory')
    args = parser.parse_args()
    args.output.mkdir(exist_ok=True, parents=True)
    files = read_sources()
    dest = args.output / f'{NAME}-{VERSION}.zip'
    if (args.output / (dest.name + '.sha256')).exists():
        raise SystemExit('Output checksum already exists')
    with zipfile.ZipFile(dest, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, data in files.items():
            info = zipfile.ZipInfo(NAME + '/' + name, date_time=(2026, 12, 28, 0, 0, 0))
            info.create_system = 3
            mode = 0o755 if data.startswith(b'#!') else 0o644
            info.external_attr = (stat.S_IFREG | mode) << 16
            z.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    with zipfile.ZipFile(dest) as z:
        if len(files) != len(z.namelist()) or z.testzip() is not None:
            raise SystemExit('Archive validation failed')
        for name, data in files.items():
            if z.read(NAME + '/' + name) != data:
                raise SystemExit('Archive differs: ' + name)
    checksum = sha(dest.read_bytes()) + '  ' + dest.name + '\n'
    with (args.output / (dest.name + '.sha256')).open('x') as f:
        f.write(checksum)
    print(f'{len(files)} entries, {dest.stat().st_size} bytes')
    print(checksum, end='')


if __name__ == '__main__':
    main()
