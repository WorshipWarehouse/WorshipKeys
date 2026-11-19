#!/usr/bin/env python3
"""Reproducible offline graph qualification; no automatic hardware qualification."""
import argparse
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import platform
import signal
import statistics
import struct
import subprocess
import sys
import time
import wave
from collections import deque

SOURCE = Path(__file__).resolve().parents[1]


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def write(path, value):
    pending = path.with_suffix(path.suffix + '.tmp')
    with pending.open('x') as stream:
        json.dump(value, stream, indent=2, sort_keys=True, allow_nan=False)
        stream.write('\n'); stream.flush(); os.fsync(stream.fileno())
    pending.replace(path)


def fresh_output(path):
    path = path.expanduser().resolve()
    if path == SOURCE or SOURCE in path.parents:
        raise ValueError('Choose a fresh output directory outside the checkout')
    path.mkdir(mode=0o700, parents=True, exist_ok=False)
    return path


def command(args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()


def execute(invocation, log, timeout, out, phase, env=None):
    child = None
    try:
        child = subprocess.Popen(invocation, stdout=log, stderr=subprocess.STDOUT, env=env, start_new_session=True)
        write(out / 'process.json', {'phase': phase, 'pid': child.pid, 'parentPID': os.getpid(),
                                   'startedUTC': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'command': invocation})
        return child.wait(timeout=timeout)
    except BaseException as error:
        if child is not None and child.poll() is None:
            os.killpg(child.pid, signal.SIGTERM)
            try: child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL); child.wait(timeout=10)
        write(out / 'failure.json', {'phase': phase, 'finished': False, 'hardwareQualified': False,
                                    'reason': type(error).__name__})
        raise


def source_files():
    spec = importlib.util.spec_from_file_location('library_runner', SOURCE / 'Tests/run-local-library.py')
    runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
    sources, _, _ = runner.plan(SOURCE)
    files = sources + [str(x.relative_to(SOURCE)) for x in (SOURCE/'Sources').glob('*.h')] + [
        'Sources/Synth.c', 'Sources/CreamCoat.c', 'Tests/test-library.sh', 'Tests/run-local-library.py',
        'Tools/MacQualification.swift', 'Tools/qualify-mac.py', 'Tools/mac_capture.py']
    return sources, sorted(set(files))


def reuse_harness(origin, out):
    origin = origin.resolve()
    provenance = json.loads((origin / 'provenance.json').read_text())
    _, names = source_files()
    if provenance['revision'] != command(['git', '-C', str(SOURCE), 'rev-parse', 'HEAD']):
        raise ValueError('Refuse compiled-artifact reuse across revisions')
    if set(names) != set(provenance['sourceSHA256']) or any(digest(SOURCE/name) != provenance['sourceSHA256'][name] for name in names):
        raise ValueError('Source hashes no longer match this build')
    executable = origin/'build/MacQualification'
    if digest(executable) != provenance['executableSHA256'] or digest(origin/'build/libUWKQualificationCore.dylib') != provenance['coreSHA256']:
        raise ValueError('Compiled artifact hashes changed')
    provenance['reusedWithinRevision'] = True
    write(out/'provenance.json', provenance)
    return executable


def compile_harness(out):
    sources, provenance_files = source_files()
    build = out / 'build'; build.mkdir()
    hashes = {name: digest(SOURCE / name) for name in sorted(set(provenance_files))}
    provenance = {'schemaVersion': 1, 'revision': command(['git', '-C', str(SOURCE), 'rev-parse', 'HEAD']),
                  'dirty': bool(command(['git', '-C', str(SOURCE), 'status', '--porcelain'])),
                  'sourceSHA256': hashes, 'optimization': 'Swift -O / C -O2, DEBUG diagnostic instrumentation',
                  'os': platform.platform(), 'machine': command(['sysctl', '-n', 'hw.model']),
                  'memoryBytes': int(command(['sysctl', '-n', 'hw.memsize'])),
                  'swift': command(['swift', '--version']), 'python': sys.version,
                  'clang': command(['xcrun', 'clang', '--version']), 'xcode': command(['xcodebuild', '-version']),
                  'hardwareQualified': False}
    write(out / 'provenance.json', provenance)
    commands = []
    for name in ['Synth', 'CreamCoat']:
        commands.append(['xcrun', 'clang', '-std=c11', '-O2', '-c', str(SOURCE / f'Sources/{name}.c'), '-o', str(build / f'{name}.o')])
    common = ['xcrun', 'swiftc', '-O', '-DDEBUG', '-module-cache-path', str(build / 'modules'),
              '-import-objc-header', str(SOURCE / 'Sources/Bridge.h'), '-disable-bridging-pch']
    commands.append(common + ['-enable-testing', '-emit-library', '-emit-module', '-parse-as-library',
        '-module-name', 'UWKQualificationCore'] + [str(SOURCE / x) for x in sources] +
        [str(build / 'Synth.o'), str(build / 'CreamCoat.o'), '-framework', 'CoreMIDI', '-lz',
         '-o', str(build / 'libUWKQualificationCore.dylib'), '-emit-module-path', str(build / 'UWKQualificationCore.swiftmodule')])
    client = build / 'MacQualification.swift'
    client.write_text('@testable import UWKQualificationCore\n' + (SOURCE / 'Tools/MacQualification.swift').read_text())
    executable = build / 'MacQualification'
    commands.append(common + ['-parse-as-library', '-I', str(build), '-L', str(build), '-lUWKQualificationCore',
        '-Xlinker', '-rpath', '-Xlinker', str(build), '-Xlinker', '-adhoc_codesign', str(client),
        '-framework', 'CoreMIDI', '-lz', '-o', str(executable)])
    write(out / 'build-commands.json', commands)
    with (out / 'build.log').open('w') as log:
        for invocation in commands:
            code = execute(invocation, log, 900, out, 'build')
            if code: raise subprocess.CalledProcessError(code, invocation)
    if any(digest(SOURCE / name) != expected for name, expected in hashes.items()):
        raise ValueError('Sources changed while building; refuse mixed-revision evidence')
    provenance['executableSHA256'] = digest(executable)
    provenance['coreSHA256'] = digest(build/'libUWKQualificationCore.dylib')
    write(out / 'provenance.json', provenance)
    return executable


_capture_spec = importlib.util.spec_from_file_location('mac_capture', SOURCE / 'Tools/mac_capture.py')
_capture_module = importlib.util.module_from_spec(_capture_spec); _capture_spec.loader.exec_module(_capture_module)
capture_latency = _capture_module.capture_latency


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='mode', required=True)
    run = commands.add_parser('run')
    run.add_argument('output', type=Path); run.add_argument('--reuse-build', type=Path); run.add_argument('--seconds', type=float, default=60)
    run.add_argument('--frames', type=int, choices=[128, 256, 512], default=128)
    run.add_argument('--layers', type=int, choices=range(1, 16), default=15)
    run.add_argument('--polyphony', type=int, choices=range(1, 9), default=4)
    run.add_argument('--fast', action='store_true'); run.add_argument('--no-effects', action='store_true'); run.add_argument('--no-tonic', action='store_true')
    run.add_argument('--recovery-interval', type=float, default=60); run.add_argument('--report-interval', type=float, default=30)
    run.add_argument('--rss-mib', type=int, default=2048); run.add_argument('--growth-mib', type=int, default=256)
    run.add_argument('--jump-threshold', type=float, default=0.2); run.add_argument('--release-rms', type=float, default=0.00001)
    run.add_argument('--minimum-signal-rms', type=float, default=0.00001); run.add_argument('--render-p99-ratio', type=float, default=0.8)
    run.add_argument('--cpu-percent', type=float, default=100)
    run.add_argument('--maximum-control-gap', type=float, default=2)
    inventory = commands.add_parser('inventory'); inventory.add_argument('output', type=Path)
    latency = commands.add_parser('latency'); latency.add_argument('capture', type=Path); latency.add_argument('output', type=Path)
    latency.add_argument('--reference-threshold', type=float, default=0.2); latency.add_argument('--output-threshold', type=float, default=0.01)
    latency.add_argument('--maximum-ms', type=float, default=100); latency.add_argument('--calibration-samples', type=int)
    latency.add_argument('--expected-trials', type=int, default=20)
    args = parser.parse_args(argv)
    if args.mode == 'run' and not (math.isfinite(args.seconds) and 1 <= args.seconds <= 86400 and
            math.isfinite(args.recovery_interval) and args.recovery_interval >= 0 and
            math.isfinite(args.report_interval) and 1 <= args.report_interval <= 300 and args.rss_mib > 0 and args.growth_mib > 0 and
            math.isfinite(args.jump_threshold) and args.jump_threshold > 0 and math.isfinite(args.release_rms) and args.release_rms > 0 and
            math.isfinite(args.minimum_signal_rms) and args.minimum_signal_rms > 0 and math.isfinite(args.render_p99_ratio) and args.render_p99_ratio > 0 and math.isfinite(args.cpu_percent) and args.cpu_percent > 0 and math.isfinite(args.maximum_control_gap) and args.maximum_control_gap > 0):
        parser.error('Invalid declared duration, resource limit, interval or audio threshold')
    out = fresh_output(args.output)
    if args.mode == 'latency':
        result = capture_latency(args.capture, args.reference_threshold, args.output_threshold, args.maximum_ms,
                                 args.calibration_samples, args.expected_trials)
        write(out / 'latency.json', result)
        return 0 if result['status'] == 'valid_intervals' else 1
    if platform.system() != 'Darwin': raise ValueError('Native graph runs require macOS')
    executable = reuse_harness(args.reuse_build, out) if args.mode == 'run' and args.reuse_build else compile_harness(out)
    env = {k: v for k, v in os.environ.items() if not k.startswith('STAGEKEYS_')}
    env['STAGEKEYS_DATA_DIR'] = str(out / 'data')
    if args.mode == 'inventory':
        with (out / 'inventory.json').open('w') as log:
            subprocess.run([str(executable), 'inventory'], env=env, stdout=log, check=True, timeout=30)
        return 0
    configuration = {'durationSeconds': args.seconds, 'blockFrames': args.frames, 'layers': args.layers, 'polyphony': args.polyphony,
                     'tonic': not args.no_tonic, 'effects': not args.no_effects, 'wallPaced': not args.fast,
                     'recoveryIntervalSeconds': args.recovery_interval, 'reportIntervalSeconds': args.report_interval,
                     'maximumRSSBytes': args.rss_mib*1024**2, 'maximumRSSGrowthBytes': args.growth_mib*1024**2,
                     'maximumAdjacentJump': args.jump_threshold, 'maximumReleaseRMS': args.release_rms,
                     'minimumSignalRMS': args.minimum_signal_rms, 'maximumRenderP99Ratio': args.render_p99_ratio,
                     'maximumAverageCPUPercent': args.cpu_percent, 'maximumControlGapSeconds': args.maximum_control_gap}
    write(out / 'configuration.json', configuration)
    context = {'loadAverageBefore': os.getloadavg(), 'hardwareQualified': False}
    write(out/'context.json', context)
    with (out / 'run.log').open('w') as log:
        code = execute([str(executable), 'run', str(out/'configuration.json'), str(out)], log, args.seconds+600, out, 'native_run', env)
    context['loadAverageAfter'] = os.getloadavg()
    write(out/'context.json', context)
    if not (out / 'result.json').exists():
        write(out / 'failure.json', {'phase': 'native_run', 'returnCode': code, 'finished': False, 'hardwareQualified': False})
    return code if code else (0 if (out/'result.json').exists() else 1)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    try: sys.exit(main())
    except KeyboardInterrupt:
        print('Qualification interrupted; incomplete runs are unqualified', file=sys.stderr); sys.exit(130)
    except (ValueError, OSError, subprocess.SubprocessError, wave.Error) as error:
        print(str(error), file=sys.stderr); sys.exit(2)
