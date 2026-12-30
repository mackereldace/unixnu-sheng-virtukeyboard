#!/usr/bin/env python3
"""Run the real app-side reporter and receiver in separate host processes.

An embedded XPC service exists only inside the temporary test bundle. No
installation, global job, UI automation, Accessibility or HID device is used.
"""
import json
from pathlib import Path
import plistlib
import subprocess as sp
from tempfile import TemporaryDirectory

tests = Path(__file__).resolve().parent
root = tests.parent
service_id = 'org.unixnu.test.focus-service'
sources = [root / f'{name}.swift' for name in ('Status/Visibility', 'CoverPolicy', 'TextFocus', 'FocusReceiver')]
with TemporaryDirectory(prefix='focus-ipc-') as folder:
    d = Path(folder)
    generated = d / 'Fixture.swift'
    generated.write_text('let fixtureDirectory = ' + json.dumps(str(d)) + '\n')
    app = d / 'FocusCheck.app'
    service = app / 'Contents/XPCServices' / (service_id + '.xpc')
    for bundle, name, identifier, kind in [(service, 'Listener', service_id, 'XPC!'),
                                          (app, 'FocusCheck', 'org.unixnu.test.focus', 'APPL')]:
        target = bundle / 'Contents/MacOS' / name
        target.parent.mkdir(parents=True, exist_ok=True)
        info = dict(CFBundleName=name, CFBundleIdentifier=identifier, CFBundleExecutable=name,
                    CFBundleVersion='1', CFBundlePackageType=kind, CFBundleInfoDictionaryVersion='6.0')
        if bundle == service:
            info['XPCService'] = {'ServiceType': 'Application', 'RunLoopType': 'dispatch_main'}
        (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        flags = ['-D', 'FOCUS_SERVICE'] if bundle == service else []
        sp.run(['xcrun', 'swiftc', '-warnings-as-errors', '-module-cache-path', d / 'cache',
                *flags, *sources, tests / 'FocusIPC.swift', generated, '-o', target], check=True)
        sp.run(['codesign', '-f', '-s', '-', '--timestamp=none', bundle], check=True)
    sp.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    sp.run([app / 'Contents/MacOS/FocusCheck'], timeout=15, check=True)
