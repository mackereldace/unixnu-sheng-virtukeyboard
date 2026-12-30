#!/usr/bin/env python3
"""Exercise installer and rollback in temporary copies of unmodified UniXNU sources."""
import argparse
import hashlib
import os
from pathlib import Path
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'integrate.py'
module = runpy.run_path(str(SCRIPT))
if not __debug__:
    sys.exit('Run tests without Python -O')


def tree(path):
    def digest(p):
        if p.is_symlink():
            return 'link', os.readlink(p)
        if p.is_dir():
            return 'dir',
        return stat.S_IMODE(p.stat().st_mode), hashlib.sha256(p.read_bytes()).hexdigest()
    return {p.relative_to(path).as_posix(): digest(p) for p in path.rglob('*')}


def copy_baseline(args, roots):
    files = {(key, name) for key, name, *_ in module['COVER'] + module['FULL']}
    files.add(('board', 'board.toml'))
    for name in ['scripts/addon-add-dir.py', 'scripts/unixnu/tree.py', 'scripts/mesa_patch_identity.py',
                 'scripts/trust-append-module.py']:
        files.add(('core', name))
    for key, name in sorted(files):
        src = getattr(args, key) / name
        dest = roots[key] / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dest)
    board = roots['board'] / 'board.toml'
    assert 'tablet_keyboard' not in module['runtime_config'](board.read_bytes()), 'use a clean upstream board'
    with board.open('a') as f:
        f.write('\n# local settings must survive\n')
    (roots['core'] / 'untouched.txt').write_text('local file\n')


def exercise(args, temp):
    project = temp / 'fixtures with spaces'
    roots = {'board': project / 'UniXNU-sheng', 'core': project / 'UniXNU'}
    copy_baseline(args, roots)
    cfg = roots['board'] / 'board.toml'
    initial_config = tomllib.loads(cfg.read_text())
    original = tree(project)

    def command(action, mode='full', backup=None, error=None):
        cmd = [sys.executable, SCRIPT, action, '--mode', mode, '--board', roots['board']]
        if mode == 'full':
            cmd += ['--core', roots['core']]
        if backup:
            cmd += ['--backup', temp / backup]
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=25)
        if error is not None:
            assert result.returncode != 0 and error in result.stderr, (result.stdout, result.stderr)
        else:
            assert result.returncode == 0, (result.stdout, result.stderr)
        return result.stdout

    command('check')
    assert tree(project) == original
    command('verify', error='not fully integrated')
    command('apply', 'cover', 'cover-only')
    command('verify', 'cover')
    covered = tree(project)
    delta = {k for k in original.keys() | covered.keys() if original.get(k) != covered.get(k)}
    assert delta == {'UniXNU-sheng/' + x[1] for x in module['COVER']}
    boot = roots['board'] / 'package/BootDiagExport.c'
    assert 'unixnu_keyboard_cover' in boot.read_text() and 'unixnu_vhid' not in boot.read_text()
    print('PASS read-only check, cover-only changes exactly three files, no virtual HID hook')
    command('apply', backup='upgrade')
    command('verify')
    command('verify', 'cover')
    assert '0 changed' in command('apply', backup='no-op')
    assert not (temp / 'no-op').exists()
    full_config = tomllib.loads(cfg.read_text())
    assert full_config['os_overrides'][module['PROFILE']]['payload']['runtime'].pop('tablet_keyboard') is True
    assert full_config == initial_config
    assert '# local settings must survive' in cfg.read_text()
    complete = tree(project)
    command('rollback', backup='upgrade')
    assert tree(project) == covered
    command('rollback', 'cover', 'cover-only')
    assert tree(project) == original
    print('PASS cover to full upgrade, repeat apply, only one TOML key, both rollbacks exact')

    command('apply', backup='fresh')
    assert tree(project) == complete
    agent = roots['core'] / 'scripts/tablet-keyboard/Agent.swift'
    saved = agent.read_bytes()
    agent.write_bytes(saved + b'// local edit\n')
    edited = tree(project)
    command('rollback', backup='fresh', error='changed since apply')
    assert tree(project) == edited
    command('apply', backup='different', error='refusing overwrite')
    assert tree(project) == edited
    agent.write_bytes(saved)
    command('rollback', backup='fresh')
    assert tree(project) == original
    print('PASS direct full install, changed-file guards on install and rollback, exact restoration')

    # Simulate a failure after the installer has created new directories as well.
    plan = module['Plan'](roots)
    plan.build('full')
    write = plan.write
    count = 0

    def fail_late(*argv):
        nonlocal count
        count += 1
        if count == len(plan.changes()) - 1:
            raise OSError('simulated interruption')
        return write(*argv)

    with patch.object(plan, 'write', side_effect=fail_late):
        try:
            plan.commit()
        except OSError as exc:
            assert 'simulated interruption' in str(exc)
        else:
            raise AssertionError('simulated interruption was not caught')
    assert tree(project) == original
    old = cfg.read_bytes()
    cfg.write_bytes(old.replace(b'"build" = "26C5035r"', b'"build" = "other"'))
    wrong = tree(project)
    command('apply', backup='refused', error='target/build')
    assert tree(project) == wrong
    cfg.write_bytes(old.replace(b'"keyboard=1"', b'"keyboard=0"'))
    command('check', error='keyboard=1')
    cfg.write_bytes(old.replace(b'"keyboard=1"', b'"keyboard=1", "vhid=0"'))
    command('check', error='disables the HID')
    cfg.write_bytes(old)
    link = roots['core'] / 'scripts/tablet-keyboard'
    link.symlink_to(temp, target_is_directory=True)
    linked = tree(project)
    command('apply', backup='bad-link', error='refusing symlink')
    assert tree(project) == linked
    link.unlink()
    assert tree(project) == original
    print('PASS interrupted write recovery, disabled hardware, unsupported build and symlink refused before writes')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--core', required=True, type=Path)
    parser.add_argument('--board', required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='uxkbd-integration-') as tmp:
        exercise(args, Path(tmp))
