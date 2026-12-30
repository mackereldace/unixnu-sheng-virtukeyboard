#!/usr/bin/env python3
"""Test the module locally. Optional --core and --board exercise the integrated addon."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import struct
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
UI = ROOT / 'Runtime'
if not __debug__:
    sys.exit('Run tests without Python -O')
sys.dont_write_bytecode = True
os.environ['PYTHONDONTWRITEBYTECODE'] = '1'


def run(*args, cwd=ROOT):
    sp.run([str(x) for x in args], cwd=cwd, check=True, timeout=420)


def host_tests(work):
    swiftbuild = work / 'swiftpm'
    run('xcrun', 'swift', 'test', '--scratch-path', swiftbuild, '--cache-path', work / 'swift-cache',
        '--disable-automatic-resolution')
    once = json.loads(sp.check_output([swiftbuild / 'debug/unixnu-keyboard-status', '--once'], timeout=10))
    assert set(once) == {'cover', 'capsLock', 'virtualKeyboardRegistered'}
    assert once['cover'] in ('unknown', 'attached', 'detached')
    print('PASS read-only CLI output schema')
    deck = ['KeyboardGeometry', 'Protocol', 'TouchState', 'KeyboardView', 'KeySurface']
    cases = {'PolicyTests': ['Protocol', 'Status/Visibility', 'CoverPolicy'],
             'FocusWorkTests': ['FocusWork', 'Status/Visibility', 'CoverPolicy'],
             'TouchTests': deck, 'SurfaceMouseTests': deck}
    for kind, sources in cases.items():
        exe = work / kind
        run('xcrun', 'swiftc', '-warnings-as-errors', '-O', '-module-cache-path', work / 'cache',
            '-target', 'arm64-apple-macos27.0', *(UI / (s + '.swift') for s in sources),
            UI / 'tests' / (kind + '.swift'), '-o', exe)
        run(exe)
    run(sys.executable, UI / 'tests/check-focus-ipc.py')
    run('c++', '-std=c++17', '-Wall', '-Wextra', '-Werror', '-g', '-O1', '-fsanitize=address,undefined',
        '-I', ROOT / 'Tests/MockHID', ROOT / 'Integration/sheng/package/tests/virtual_keyboard_host.cpp',
        '-o', work / 'vhid')
    run(work / 'vhid')


def validate_pair(pair):
    meta = json.loads((pair / 'report.json').read_text())
    assert meta['arch'] == 'arm64e' and len(meta['files']) == 6
    for path, sha in meta['files'].items():
        assert hashlib.sha256((pair / path).read_bytes()).hexdigest() == sha
    app = pair / 'bin/UniXNUKeyboardAgent.app'
    hud = app / 'Contents/MacOS/unixnu-tablet-keyboard'
    daemon = pair / 'bin/unixnu-keyboardd'
    assert meta['client'].encode() in daemon.read_bytes()
    run('codesign', '--verify', '--deep', '--strict', app)
    for exe, label in [(hud, 'client'), (daemon, 'daemon')]:
        assert sp.check_output(['lipo', '-archs', exe], text=True).strip() == 'arm64e'
        run('codesign', '--verify', '--strict', exe)
        detail = sp.run(['codesign', '-dvvv', exe], capture_output=True, check=True, text=True).stderr
        assert ('CDHash=' + meta[label] + '\n') in detail
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    assert info['CFBundleVersion'] == '36.1' and info['LSUIElement']
    label = 'org.unixnu.tablet-keyboard'
    assert info['CFBundleIdentifier'] == label
    for folder, ident, exe in [('agents', label, hud), ('daemons', label + '.hid', daemon)]:
        job = plistlib.loads((pair / folder / (ident + '.plist')).read_bytes())
        assert job['RunAtLoad'] and job['KeepAlive'] and job['Label'] == ident
        assert job['ProgramArguments'] == ['/private/var/ngpu/' + exe.relative_to(pair).as_posix()]
        if folder == 'agents':
            assert job['LimitLoadToSessionType'] == 'Aqua' and job['MachServices'] == {label + '.focus': True}
        else:
            assert job['UserName'] == 'root' and job['MachServices'] == {ident: True}
    print('PASS 6 runtime files, arm64e signatures, bound UI identity and job paths')
    return meta


def integrated_test(core, board, work):
    run(sys.executable, ROOT / 'integrate.py', 'verify', '--core', core, '--board', board)
    run(sys.executable, board / 'scripts/check-keyboard-cover-host.py', cwd=board)
    scripts = core / 'scripts'
    runtime = runpy.run_path(str(scripts / 'build-boot-runtime.py'))
    addon = runpy.run_path(str(scripts / 'addon-add-dir.py'))
    seed = work / 'fixture.bin'
    sentinel = ('etc/untouched.txt', 0o644, b'unchanged')
    addon['write'](seed, [sentinel])
    temp, out = work / 'staging', work / 'output'
    temp.mkdir()
    out.mkdir()
    build = runtime['build_tablet_keyboard_runtime']
    for req in [dict(target='ios27', build='26C5035r'), dict(target='macos27', build='unverified')]:
        try:
            build(req, seed, temp, out, 16384)
        except ValueError:
            pass
        else:
            raise AssertionError('unsupported runtime was accepted')
    blob = build(dict(target='macos27', build='26C5035r'), seed, temp, out, 16384)
    meta = validate_pair(temp / 'tablet-keyboard')
    assert meta == json.loads((out / 'tablet-keyboard.json').read_text())
    entries = addon['read'](blob)
    assert len(entries) == 7 and sentinel in entries
    packed = {name: (mode, data) for name, mode, data in entries}
    assert len(packed) == len(entries)
    for name, sha in meta['files'].items():
        dest = name.replace('agents/', 'Library/LaunchAgents/').replace('daemons/', 'Library/LaunchDaemons/')
        mode, data = packed[dest]
        assert hashlib.sha256(data).hexdigest() == sha
        assert mode == (0o755 if data[:4] == b'\xcf\xfa\xed\xfe' else 0o644)
    signing = runtime['addon_hashes'](blob, work / 'readback')
    assert set(signing) == {meta['client'], meta['daemon']}
    # Use a new, empty in-memory fixture. Never consume a device trust file.
    empty, result = work / 'empty.bundle', work / 'test.bundle'
    empty.write_bytes(struct.pack('<I', 0))
    run(sys.executable, scripts / 'trust-append-module.py', empty, result, *signing)
    data = result.read_bytes()
    assert struct.unpack_from('<2I', data) == (1, 8)
    version, _, count = struct.unpack_from('<I16sI', data, 8)
    assert (version, count) == (2, 2)
    assert {data[x:x+20].hex() for x in (32, 56)} == set(signing)
    print('PASS UniXNU runtime addon round trip, unrelated entry preserved, 2 signed identities, unsupported profiles rejected')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--core', type=Path)
    p.add_argument('--board', type=Path)
    args = p.parse_args()
    if bool(args.core) != bool(args.board):
        p.error('supply both --core and --board')
    with tempfile.TemporaryDirectory(prefix='uxkbd-test-') as td:
        work = Path(td)
        host_tests(work)
        if args.core:
            integrated_test(args.core.resolve(), args.board.resolve(), work)
        else:
            run(sys.executable, UI / 'build.py', work / 'pair')
            validate_pair(work / 'pair')
    print('PASS local tests. Hardware, application permissions and boot were not tested.')


if __name__ == '__main__':
    main()
