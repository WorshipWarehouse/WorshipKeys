#!/usr/bin/env python3
"""Synthetic capture analysis and output-safety tests; no hardware pass implied."""
import importlib.util
from pathlib import Path
import tempfile
import struct
import unittest
import wave
import json
import os
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('qualification', ROOT / 'Tools/qualify-mac.py')
qualification = importlib.util.module_from_spec(spec); spec.loader.exec_module(qualification)


class CaptureTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.root = Path(self.scratch.name)
        self.capture = self.root / 'generated.wav'

    def tearDown(self):
        self.scratch.cleanup()

    def fixture(self, missing=False, active=False, channels=2, width=2):
        rate = 48000
        values = [[0, 0] for _ in range(rate * 5)]
        for index in range(20):
            reference = 1000 + index * 9600
            for frame in range(reference, reference + 8): values[frame][0] = 25000
            if active:
                for frame in range(reference - 250, reference + 4): values[frame][1] = 3000
            if not missing or index != 3:
                for frame in range(reference + 576, reference + 584): values[frame][1] = 5000
        with wave.open(str(self.capture), 'wb') as out:
            out.setnchannels(channels); out.setsampwidth(width); out.setframerate(rate)
            out.writeframes(b''.join(b''.join((value * 2**(width*8-16)).to_bytes(width,'little',signed=True) for value in (row if channels==2 else row+[0])) for row in values))

    def test_exact_offsets_and_calibration(self):
        self.fixture()
        result = qualification.capture_latency(self.capture, calibration_samples=48)
        self.assertEqual(result['status'], 'valid_intervals')
        self.assertEqual(result['validTrials'], 20)
        self.assertEqual(result['rawIntervalMilliseconds']['median'], 12)
        self.assertEqual(result['correctedIntervalMilliseconds']['median'], 11)
        self.assertEqual(result['trials'][0]['rawSamples'], 576)
        self.assertFalse(result['hardwareQualified'])
        self.assertEqual(result['captureSHA256'], qualification.digest(self.capture))

    def test_native_24_and_32_bit_captures(self):
        for width in [3,4]:
            self.fixture(width=width)
            result=qualification.capture_latency(self.capture,calibration_samples=48)
            self.assertEqual(result['pcmBits'],width*8)
            self.assertEqual(result['correctedIntervalMilliseconds']['median'],11)
            self.assertEqual(result['status'],'valid_intervals')

    def test_missing_output_is_not_discarded(self):
        self.fixture(missing=True)
        result = qualification.capture_latency(self.capture)
        self.assertEqual(result['status'], 'invalid_capture')
        self.assertEqual(result['validTrials'], 19)
        self.assertEqual(result['detectedTrials'], 20)
        self.assertIsNone(result['correctedIntervalMilliseconds'])

    def test_held_signal_is_not_zero_latency(self):
        self.fixture(active=True)
        result = qualification.capture_latency(self.capture)
        self.assertEqual(result['status'], 'invalid_capture')
        self.assertEqual(result['validTrials'], 0)

    def test_wrong_format(self):
        self.fixture(channels=3)
        with self.assertRaises(ValueError): qualification.capture_latency(self.capture)

    def test_thresholds_and_calibration_refuse_nonsense(self):
        self.fixture()
        for options in [{'reference_threshold': float('nan')}, {'output_threshold': 0}, {'expected_trials': 0}, {'calibration_samples': 1000}]:
            with self.assertRaises(ValueError): qualification.capture_latency(self.capture, **options)

    def test_existing_output_is_never_replaced(self):
        sentinel = self.root / 'sentinel'; sentinel.write_text('kept')
        with self.assertRaises(FileExistsError): qualification.fresh_output(self.root)
        self.assertEqual(sentinel.read_text(), 'kept')

    def test_checkout_output_refused(self):
        with self.assertRaises(ValueError): qualification.fresh_output(ROOT / 'unsafe-qualification-output')

    def test_atomic_json_refuses_nonfinite(self):
        path = self.root / 'report.json'
        with self.assertRaises(ValueError): qualification.write(path, {'value': float('nan')})
        self.assertFalse(path.exists())

    def test_timeout_keeps_failure_and_reaps_child(self):
        with (self.root/'child.log').open('w') as log:
            with self.assertRaises(subprocess.TimeoutExpired):
                qualification.execute([sys.executable,'-c','import time; time.sleep(30)'],log,0.05,self.root,'test')
        evidence=json.loads((self.root/'failure.json').read_text())
        self.assertFalse(evidence['finished']); self.assertFalse(evidence['hardwareQualified'])
        process=json.loads((self.root/'process.json').read_text())
        with self.assertRaises(ProcessLookupError): os.kill(process['pid'],0)

    def test_reuse_refuses_changed_binary(self):
        build=self.root/'build';build.mkdir()
        executable=build/'MacQualification';executable.write_text('original')
        core=build/'libUWKQualificationCore.dylib';core.write_text('core')
        _,names=qualification.source_files()
        evidence={'revision':qualification.command(['git','-C',str(ROOT),'rev-parse','HEAD']),
                  'sourceSHA256':{name:qualification.digest(ROOT/name) for name in names},
                  'executableSHA256':qualification.digest(executable),'coreSHA256':qualification.digest(core)}
        (self.root/'provenance.json').write_text(json.dumps(evidence))
        executable.write_text('tampered')
        with self.assertRaises(ValueError): qualification.reuse_harness(self.root,self.root)


if __name__ == '__main__': unittest.main()
