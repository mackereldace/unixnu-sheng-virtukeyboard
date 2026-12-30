#!/usr/bin/env python3
"""Check, apply or roll back the sheng keyboard changes in source checkouts.

No network, launchctl, device access, Git index changes or privileged writes.
The 'check' command constructs every patch in a disposable directory.
"""
import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess as sp
import sys
import tempfile
from uuid import uuid4

if sys.version_info < (3, 11):
    sys.exit("Python 3.11 or newer is required")
import tomllib

ROOT = Path(__file__).resolve().parent
INTEGRATION = ROOT / 'Integration'
PATCH = INTEGRATION / 'patches'
VERSION = '1.0.0'
PROFILE = 'macos-27.3-26C5035r'
OLD = json.loads((INTEGRATION / 'v36-files.json').read_text())
RUNTIME = sorted([*OLD, 'Status/KeyboardStatus.swift', 'Status/Visibility.swift'])
DRIVER = ['package/ShengVirtualHid.cpp', 'package/tests/virtual_keyboard_host.cpp']
# Reject an incompatible implementation of an existing hook instead of appending
# a second registration. Patches are generated from source, not boot images.
COVER = [
    ('board', 'package/KeyboardCover.cpp', 'cover-device', 'sheng_keyboard_cover_terminate('),
    ('board', 'package/KeyboardProbe.cpp', 'cover-link', 'native_keyboard_cover_present'),
    ('board', 'package/BootDiagExport.c', 'cover-status', 'unixnu_keyboard_cover SYSCTL_HANDLER_ARGS'),
]
FULL = [
    ('board', 'package/BootDiagExport.c', 'hid-status', 'unixnu_vhid SYSCTL_HANDLER_ARGS'),
    ('board', 'package/HidInputProbe.cpp', 'hid-probe', 'sheng_vhid_allocate('),
    ('board', 'scripts/build-gop-legacy-display-27.py', 'hid-build', 'ShengVirtualHid.cpp'),
    ('board', 'package/tests/keyboard-hid/MockHid.h', 'hid-test', 'count <= length - offset);'),
    ('core', 'scripts/build-boot-runtime.py', 'runtime-addon', 'def build_tablet_keyboard_runtime('),
    ('core', 'scripts/unixnu/runtime.py', 'runtime-request', "spec.get('tablet_keyboard')"),
]
ALLOWED = {(scope, rel) for scope, rel, *_ in COVER + FULL}
ALLOWED |= {('board', 'board.toml')} | {('board', rel) for rel in DRIVER}
ALLOWED |= {('core', 'scripts/tablet-keyboard/' + rel) for rel in RUNTIME}


class Conflict(Exception):
    pass


def sha(data):
    return None if data is None else hashlib.sha256(data).hexdigest()


def path_in(root, name):
    p = Path(name)
    if p.is_absolute() or '..' in p.parts or not p.parts:
        raise Conflict(f'invalid relative path: {name}')
    result = root
    for part in p.parts:
        result /= part
        if result.is_symlink():
            raise Conflict(f'refusing symlink: {result}')
    return result


@dataclass(frozen=True)
class File:
    content: bytes | None
    mode: int | None = None

    @classmethod
    def read(cls, path):
        if path.is_symlink():
            raise Conflict(f'refusing symlink: {path}')
        if not path.exists():
            return cls(None)
        if not path.is_file():
            raise Conflict(f'expected regular file: {path}')
        return cls(path.read_bytes(), stat.S_IMODE(path.stat().st_mode))

    def stamp(self):
        return {'sha256': sha(self.content), 'mode': self.mode}


def patch_text(stage, name, original, tag, marker):
    patch = PATCH / (tag + '.patch')
    diff = patch.read_text()
    if not diff.startswith(f'diff --git a/{name} b/{name}\n--- a/{name}\n+++ b/{name}\n'):
        raise Conflict(f'unexpected patch target: {tag}')
    path = stage / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(original)
    already = marker.encode() in original
    if already and tag == 'cover-status':
        # The full build inserts a second sysctl before this block. Context
        # around it changes, but the complete read-only implementation must match.
        block = '\n'.join(line[1:] for line in diff.splitlines()
                          if line.startswith('+') and not line.startswith('+++')).strip()
        if original.count(block.encode()) == 1:
            return original
    cmd = ['git', '-C', str(stage), 'apply', '--whitespace=nowarn']
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env['GIT_CEILING_DIRECTORIES'] = str(stage.parent)
    # Git applies all hunks of this one file in scratch or fails as a unit.
    args = ['--check', '--reverse'] if already else []
    result = sp.run([*cmd, *args, patch], capture_output=True, env=env, text=True)
    if result.returncode:
        raise Conflict(f'{name}: cannot verify {tag}. Inspect {patch.name} and local edits.\n'
                       + result.stderr.strip())
    return path.read_bytes()


def runtime_config(data):
    try:
        payload = tomllib.loads(data.decode())['os_overrides'][PROFILE]['payload']
        rt = payload['runtime']
    except (KeyError, TypeError, ValueError) as exc:
        raise Conflict(f'board.toml has no valid {PROFILE} payload.runtime') from exc
    if (rt.get('target'), rt.get('build')) != ('macos27', '26C5035r'):
        raise Conflict('board.toml target/build must be macos27 / 26C5035r')
    flags = payload.get('kernel_args', [])
    if 'keyboard=1' not in flags or 'keyboard=0' in flags:
        raise Conflict('this profile must have the sheng keyboard enabled (keyboard=1)')
    return rt


class Plan:
    def __init__(self, roots):
        self.roots = roots
        self.files = {}
        self.created_dirs = []

    def destination(self, key):
        scope, rel = key
        if key not in ALLOWED or scope not in self.roots:
            raise Conflict(f'unknown destination {scope}/{rel}')
        return path_in(self.roots[scope], rel)

    def current(self, key):
        if key not in self.files:
            f = File.read(self.destination(key))
            self.files[key] = (f, f)
        return self.files[key][1]

    def set(self, key, data):
        prev = self.current(key)
        self.files[key] = (self.files[key][0], File(data, prev.mode if prev.mode is not None else 0o644))

    def add(self, key, source, prior=None):
        f = self.current(key)
        data = source.read_bytes()
        if f.content not in (None, data) and sha(f.content) != prior:
            raise Conflict(f'{self.destination(key)}: different local file, refusing overwrite')
        self.set(key, data)

    def build(self, mode):
        board = self.roots['board']
        cfg = path_in(board, 'board.toml')
        if not cfg.is_file():
            raise Conflict(f'not a sheng checkout: {board}')
        rt = runtime_config(cfg.read_bytes())
        if mode == 'full':
            flags = tomllib.loads(cfg.read_text())['os_overrides'][PROFILE]['payload'].get('kernel_args', [])
            if 'vhid=0' in flags or 'offline-hid-input=0' in flags:
                raise Conflict('this profile disables the HID input path')
            if rt.get('enabled', True) is not True or rt.get('gpu_addon') is not True:
                raise Conflict('the macOS runtime and its GPU addon must be enabled')
            if rt.get('tablet_keyboard', True) is not True:
                raise Conflict('tablet_keyboard already explicitly disabled; resolve this choice first')
            for name in ['scripts/addon-add-dir.py', 'scripts/unixnu/tree.py', 'scripts/mesa_patch_identity.py',
                         'scripts/trust-append-module.py']:
                if not path_in(self.roots['core'], name).is_file():
                    raise Conflict('missing UniXNU tool: ' + name)
        with tempfile.TemporaryDirectory(prefix='uxkbd-check-') as work:
            for scope, name, tag, marker in COVER + (FULL if mode == 'full' else []):
                key = scope, name
                data = self.current(key).content
                if data is None:
                    raise Conflict(f'missing source: {self.destination(key)}')
                self.set(key, patch_text(Path(work), name, data, tag, marker))
            if mode == 'cover':
                return
            key = ('board', 'board.toml')
            before = self.current(key).content
            if 'tablet_keyboard' not in rt:
                after = patch_text(Path(work), key[1], before, 'enable', '"tablet_keyboard" = true')
                expected = tomllib.loads(before.decode())
                expected['os_overrides'][PROFILE]['payload']['runtime']['tablet_keyboard'] = True
                if tomllib.loads(after.decode()) != expected:
                    raise Conflict('board.toml changes outside the requested runtime option')
                self.set(key, after)
            for rel in DRIVER:
                self.add(('board', rel), INTEGRATION / 'sheng' / rel)
            for rel in RUNTIME:
                self.add(('core', 'scripts/tablet-keyboard/' + rel),
                         path_in(ROOT / 'Runtime', rel), OLD.get(rel))

    def changes(self):
        return [(key, *pair) for key, pair in self.files.items() if pair[0] != pair[1]]

    def save(self, folder):
        if any(folder == path or path in folder.parents for path in [*self.roots.values(), ROOT]):
            raise Conflict('put the backup outside the module and both checkouts')
        folder.mkdir(mode=0o700, parents=True, exist_ok=False)
        manifest = {'version': VERSION, 'files': [], 'created_dirs': []}
        new_dirs = set()
        for (scope, name), before, after in self.changes():
            parent = Path(name).parent
            while parent.parts and not path_in(self.roots[scope], parent).exists():
                new_dirs.add((scope, parent.as_posix()))
                parent = parent.parent
            if before.content is not None:
                p = folder / scope / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(before.content)
            manifest['files'].append(dict(scope=scope, path=name, before=before.stamp(), after=after.stamp()))
        manifest['created_dirs'] = sorted(new_dirs)
        (folder / 'backup.json').write_text(json.dumps(manifest, indent=2) + '\n')

    def restore(self, folder):
        backup = json.loads(path_in(folder, 'backup.json').read_text())
        if backup['version'] != VERSION:
            raise Conflict('incompatible backup version')
        for item in backup['files']:
            scope, name = item['scope'], item['path']
            key = scope, name
            if key in self.files:
                raise Conflict('duplicate backup entry')
            now = self.current(key)
            dest = self.destination(key)
            if now.stamp() != item['after']:
                raise Conflict(f'{dest}: changed since apply; nothing restored')
            mode = item['before']['mode']
            content = None
            if mode is not None:
                if not isinstance(mode, int) or not 0 <= mode <= 0o777:
                    raise Conflict('invalid file permissions in backup')
                content = path_in(folder, scope + '/' + name).read_bytes()
            old = File(content, mode)
            if old.stamp() != item['before']:
                raise Conflict('backup mismatch: ' + name)
            self.files[key] = (now, old)

        candidates = {(scope, p.as_posix()) for (scope, name), _, old in self.changes()
                      if old.content is None for p in Path(name).parents if p.parts}
        for scope, directory in backup.get('created_dirs', []):
            if (scope, directory) not in candidates:
                raise Conflict('unexpected directory in backup')
            self.created_dirs.append(path_in(self.roots[scope], directory))

    def prune_empty(self):
        for directory in sorted(self.created_dirs, key=lambda p: len(p.parts), reverse=True):
            try:
                directory.rmdir()
            except OSError:
                pass  # Retain a directory if the developer put anything else in it.

    def write(self, key, before, after):
        dest = self.destination(key)
        if File.read(dest) != before:
            raise Conflict(f'file changed during operation: {dest}')
        if after.content is None:
            dest.unlink()
            return
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=dest.parent, prefix='.uxkbd-', delete=False) as fp:
            tmp = Path(fp.name)
            try:
                fp.write(after.content)
                fp.flush()
                os.fchmod(fp.fileno(), after.mode)
                if before.content is None:
                    os.link(tmp, dest)  # atomic create, never replace a concurrent file
                else:
                    if File.read(self.destination(key)) != before:
                        raise Conflict('concurrent edit: ' + str(dest))
                    os.replace(tmp, dest)
            finally:
                tmp.unlink(missing_ok=True)

    def commit(self):
        done = []
        missing = set()
        for key, before, _ in self.changes():
            if before.content is None:
                dest = self.destination(key).parent
                while not dest.exists():
                    missing.add(dest)
                    dest = dest.parent
        try:
            for key, before, after in self.changes():
                self.write(key, before, after)
                done.append((key, after, before))
            for key, current, _ in done:
                if File.read(self.destination(key)) != current:
                    raise Conflict(f'bad readback: {key}')
        except BaseException:
            for key, now, original in reversed(done):
                try:
                    self.write(key, now, original)
                except (OSError, Conflict) as exc:
                    print(f'rollback incomplete: {exc}', file=sys.stderr)
            self.created_dirs = list(missing)
            self.prune_empty()
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['check', 'apply', 'verify', 'rollback'])
    parser.add_argument('--core', type=Path, help='UniXNU checkout (full mode)')
    parser.add_argument('--board', required=True, type=Path, help='UniXNU-sheng checkout')
    parser.add_argument('--mode', choices=['full', 'cover'], default='full')
    parser.add_argument('--backup', type=Path, help='new backup directory for apply, saved directory for rollback')
    args = parser.parse_args()
    roots = {'board': args.board.resolve(strict=True)}
    if args.core:
        roots['core'] = args.core.resolve(strict=True)
    if args.mode == 'full' and not args.core:
        parser.error('full mode needs --core')
    if len(set(roots.values())) != len(roots):
        raise Conflict('use distinct core and board checkouts')
    plan = Plan(roots)
    if args.command == 'rollback':
        if not args.backup:
            parser.error('rollback needs --backup')
        plan.restore(args.backup.resolve(strict=True))
    else:
        plan.build(args.mode)
    changes = plan.changes()
    for (scope, name), before, after in changes:
        action = 'delete' if after.content is None else 'create' if before.content is None else 'update'
        print(f'{action:6}  {scope}/{name}')
    print(f'{len(changes)} changed, {len(plan.files) - len(changes)} already present')
    if args.command == 'verify' and changes:
        raise Conflict('checkout is not fully integrated')
    if args.command == 'check':
        print('Preflight complete. Source trees unchanged.')
    elif changes and args.command in ('apply', 'rollback'):
        if args.command == 'apply':
            backup = args.backup or roots['board'].parent / ('.uxkbd-backup-' + uuid4().hex[:12])
            plan.save(backup.resolve())
            print('Backup:', backup.resolve(), flush=True)
        plan.commit()
        if args.command == 'rollback':
            plan.prune_empty()
        print('Source files verified. No build, device or Git index changes.')


if __name__ == '__main__':
    try:
        main()
    except (Conflict, OSError, ValueError, KeyError, TypeError) as error:
        sys.exit('Stopped: ' + str(error))
