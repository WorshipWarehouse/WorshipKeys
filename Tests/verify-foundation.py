#!/usr/bin/env python3
"""Record a reproducible, macOS-first foundation baseline without touching app data.

Run from any directory. Evidence is written to a NEW directory outside the
checkout. This invokes existing gates; it does not sign or publish an app.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import time

REQUIRED_NOTICES = (
    'LICENSE', 'Licenses/StageKeys-MIT.txt', 'Licenses/Airwindows-MIT.txt',
    'Licenses/EXS-Parser-MIT.md', 'Licenses/StageKeys-Dense-Reverb-MIT.txt',
    'Licenses/Drawbar-BSD-3-Clause.txt', 'Licenses/DaisySP-MIT.txt',
    'Licenses/Signalsmith-DSP-MIT.txt', 'Resources/Fonts/OFL.txt',
)
DEFAULT_CHECKS = ('distribution', 'model', 'library', 'mac', 'reverb', 'parser')


def output_directory(source, output):
    source, output = source.resolve(), output.resolve()
    if output == source or source in output.parents:
        raise ValueError('Evidence directory must be outside the source checkout')
    if output.exists():
        raise ValueError('Choose a new evidence directory; existing evidence is never overwritten')
    return output


def command_output(source, *command):
    return subprocess.check_output(command, cwd=source, text=True, stderr=subprocess.STDOUT).strip()


def inventory(source):
    project = source / 'StageKeys.xcodeproj/project.pbxproj'
    text = project.read_text()
    tracked = command_output(source, 'git', 'ls-files', '-z').split('\0')
    files = {}
    for name in sorted(filter(None, tracked)):
        file = source / name
        if file.is_symlink() or not file.is_file():
            raise ValueError('Tracked input must be a regular file: ' + name)
        files[name] = hashlib.sha256(file.read_bytes()).hexdigest()
    for name in REQUIRED_NOTICES:
        if name not in files:
            raise ValueError('Required notice missing from tracked inputs: ' + name)
    if files['LICENSE'] != files['Licenses/StageKeys-MIT.txt']:
        raise ValueError('Root and bundled MIT notices differ')
    spec = importlib.util.spec_from_file_location('library_plan', source / 'Tests/run-local-library.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    sources, swift, native = module.plan(source)
    canonical = json.dumps(files, sort_keys=True, separators=(',', ':')).encode()
    return {
        'commit': command_output(source, 'git', 'rev-parse', 'HEAD'),
        'trackedInputsSHA256': hashlib.sha256(canonical).hexdigest(),
        'workingTreeDirty': bool(command_output(source, 'git', 'status', '--porcelain')),
        'files': files,
        'committedProject': 'StageKeys.xcodeproj',
        'targets': {
            'macOS': sorted(set(re.findall(r'MACOSX_DEPLOYMENT_TARGET = ([^;]+);', text))),
            'iOSInventoryOnly': sorted(set(re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = ([^;]+);', text))),
        },
        'libraryPlan': {'sources': len(sources), 'swiftTests': len(swift), 'cTests': len(native)},
        'notices': list(REQUIRED_NOTICES),
    }


def commands(source, output):
    python = sys.executable
    return {
        'distribution': [python, 'Tools/check-distribution.py', '--repo', '.'],
        'model': ['swift', 'test', '--disable-sandbox', '--manifest-cache', 'none',
                  '--package-path', 'Proposals/UniversalKeys', '--scratch-path', str(output / 'model')],
        'library': [python, 'Tests/run-local-library.py', '.', str(output / 'library')],
        'mac': ['bash', 'Tools/verify-release.sh', 'mac', str(output / 'mac')],
        'reverb': ['bash', 'Tests/test-reverb.sh'],
        'parser': [python, 'Tests/test-preset-coverage.py'],
    }


def isolated_environment(output):
    # Do not inherit optional private fixtures, personal data paths or test knobs.
    env = {key: value for key, value in os.environ.items() if not key.startswith('STAGEKEYS_')}
    env['STAGEKEYS_DATA_DIR'] = str(output / 'isolated-user-data')
    env['CLANG_MODULE_CACHE_PATH'] = str(output / 'clang-cache')
    env['SWIFTPM_MODULECACHE_OVERRIDE'] = str(output / 'swift-cache')
    # Avoid writing a CI summary into an inherited external location.
    env.pop('GITHUB_STEP_SUMMARY', None)
    return env


def run_check(name, command, source, output, env, timeout=7200):
    started = time.monotonic()
    record = {'name': name, 'status': 'failed', 'log': name + '.log'}
    try:
        with (output / record['log']).open('w') as log:
            result = subprocess.run(command, cwd=source, env=env, stdout=log,
                                    stderr=subprocess.STDOUT, timeout=timeout)
        record['exitCode'] = result.returncode
        record['status'] = 'passed' if result.returncode == 0 else 'failed'
        if name == 'library' and result.returncode == 0:
            results = json.loads((output / 'library/results.json').read_text())
            if not results or any(r['status'] not in {'passed', 'skipped'} for r in results):
                raise ValueError('Library results are empty or contain failures')
            record['counts'] = {status: sum(r['status'] == status for r in results)
                                for status in ['passed', 'skipped', 'failed']}
            if record['counts']['skipped']:
                record['status'] = 'passed-with-skips'
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError) as error:
        record['status'] = 'failed'
        record['errorType'] = type(error).__name__
    record['seconds'] = round(time.monotonic() - started, 3)
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--checks', nargs='+', choices=DEFAULT_CHECKS, default=list(DEFAULT_CHECKS))
    args = parser.parse_args()
    source = args.source.resolve()
    try:
        output = output_directory(source, args.output)
        data = inventory(source)
        toolchain = {
            'xcode': command_output(source, 'xcodebuild', '-version'),
            'swift': command_output(source, 'xcrun', 'swift', '--version'),
            'sdk': command_output(source, 'xcrun', '--show-sdk-version'),
        }
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.error(str(error))
    output.mkdir(parents=True)
    report = {
        'schemaVersion': 1, 'recordedAtUTC': datetime.now(timezone.utc).isoformat(),
        'inventory': data, 'host': {'system': platform.system(), 'machine': platform.machine(),
                                     'macOS': platform.mac_ver()[0]},
        'toolchain': toolchain,
        'checks': [], 'unverified': ['physical Mac latency/route/soak', 'reference sound fidelity',
                                    'clean-device install', 'physical iPad (deferred)', 'public distribution'],
        'allDefaultGatesExecuted': set(args.checks) == set(DEFAULT_CHECKS),
    }
    plan = commands(source, output)
    env = isolated_environment(output)
    # Save provenance even if a later command is interrupted or fails.
    def save():
        (output / 'baseline.json').write_text(json.dumps(report, indent=2) + '\n')
    save()
    for name in dict.fromkeys(args.checks):
        record = run_check(name, plan[name], source, output, env)
        report['checks'].append(record)
        save()
        print(name + ': ' + record['status'], flush=True)
    return 1 if any(r['status'] == 'failed' for r in report['checks']) else 0


if __name__ == '__main__':
    raise SystemExit(main())
