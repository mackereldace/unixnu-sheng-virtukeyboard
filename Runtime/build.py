#!/usr/bin/env python3
"""Build the matching Aqua keyboard and privileged HID service as a pair."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess as sp
import tempfile

ROOT = Path(__file__).resolve().parent
CLIENT = 'org.unixnu.tablet-keyboard'
SERVICE = CLIENT + '.hid'


def sign(binary, identifier, pagesize):
    sp.run(['codesign', '-f', '-s', '-', '--timestamp=none', '--options', 'runtime',
            '--pagesize', str(pagesize), '-i', identifier, binary], check=True)
    sp.run(['codesign', '--verify', '--strict', binary], check=True)
    detail = sp.run(['codesign', '-dvvv', binary], check=True, capture_output=True, text=True).stderr
    return re.search(r'^CDHash=([0-9a-f]{40})$', detail, re.M).group(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('--pagesize', type=int, choices=(4096, 16384), default=16384)
    args = parser.parse_args()
    out = args.output.resolve()
    # Only files produced by this invocation may enter a system addon.
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        parser.error("use a new or empty output directory")
    for folder in ['bin', 'daemons', 'agents']:
        (out / folder).mkdir(parents=True, exist_ok=True)
    # A normal LSUIElement bundle gives System Settings a selectable identity.
    # launchd still runs the Aqua component from the private runtime directory.
    bundle = out / 'bin/UniXNUKeyboardAgent.app'
    agent = bundle / 'Contents/MacOS/unixnu-tablet-keyboard'
    agent.parent.mkdir(parents=True, exist_ok=True)
    info = dict(CFBundleIdentifier=CLIENT, CFBundleName='UniXNU Keyboard',
                CFBundleDisplayName='UniXNU 平板键盘', CFBundlePackageType='APPL',
                CFBundleVersion='36.1', CFBundleShortVersionString='36.1',
                CFBundleExecutable=agent.name, LSMinimumSystemVersion='27.0',
                LSUIElement=True, NSHighResolutionCapable=True)
    (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    daemon = out / 'bin/unixnu-keyboardd'
    sdk = sp.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip()
    with tempfile.TemporaryDirectory() as work:
        cmd = ['xcrun', '--sdk', 'macosx', 'swiftc', '-sdk', sdk, '-Osize', '-whole-module-optimization',
               '-target', 'arm64e-apple-macos27.0', '-module-cache-path', work, ROOT / 'Protocol.swift']
        sp.run(cmd + [ROOT / src for src in ['Agent.swift', 'Sources.swift', 'CoverPolicy.swift', 'FocusWork.swift',
                                            'Status/KeyboardStatus.swift', 'Status/Visibility.swift',
                                            'TextFocus.swift', 'FocusReceiver.swift',
                                            'KeyboardGeometry.swift', 'TouchState.swift', 'KeySurface.swift',
                                            'KeyboardView.swift']] + ['-o', agent], check=True)
        client_hash = sign(bundle, CLIENT, args.pagesize)
        # No developer identity is assumed on this image. Bind every connection
        # to the exact UI built above, not a self-asserted bundle identifier.
        requirement = f'identifier "{CLIENT}" and cdhash H"{client_hash}"'
        sp.run(['codesign', '--verify', '-R=' + requirement, agent], check=True)
        generated = Path(work) / 'Requirement.swift'
        generated.write_text('let clientRequirement = ' + json.dumps(requirement) + '\n')
        sp.run(cmd + [ROOT / 'HIDService.swift', generated, '-o', daemon], check=True)
        daemon_hash = sign(daemon, SERVICE, args.pagesize)
        for binary in (agent, daemon):
            if sp.check_output(['lipo', '-archs', binary], text=True).strip() != 'arm64e':
                raise ValueError(f'Expected arm64e executable: {binary}')
    prefix = '/private/var/ngpu/bin/'
    jobs = {
        'agents': dict(Label=CLIENT, ProgramArguments=[prefix + agent.relative_to(out / 'bin').as_posix()],
                       LimitLoadToSessionType='Aqua', ProcessType='Interactive',
                       MachServices={CLIENT + '.focus': True}),
        'daemons': dict(Label=SERVICE, ProgramArguments=[prefix + daemon.name],
                        MachServices={SERVICE: True}, UserName='root')
    }
    for folder, job in jobs.items():
        job.update(RunAtLoad=True, KeepAlive=True, ThrottleInterval=5)
        path = out / folder / (job['Label'] + '.plist')
        path.write_bytes(plistlib.dumps(job))
        path.chmod(0o644)
        sp.run(['plutil', '-lint', path], check=True)
    files = {p.relative_to(out).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
             for folder in ('bin', 'daemons', 'agents') for p in sorted((out / folder).rglob('*'))
             if p.is_file()}
    result = dict(arch='arm64e', client=client_hash, daemon=daemon_hash, files=files)
    (out / 'report.json').write_text(json.dumps(result, indent=2) + '\n')


if __name__ == '__main__':
    main()
