"""Streaming, calibrated reference/output PCM capture analysis. Never qualifies a rig."""
import hashlib
import math
from pathlib import Path
import statistics
import struct
import sys
import wave
from collections import deque


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def capture_latency(path, reference_threshold=0.2, output_threshold=0.01, maximum_ms=100,
                    calibration_samples=None, expected_trials=20):
    if not (math.isfinite(reference_threshold) and 0 < reference_threshold < 1 and
            math.isfinite(output_threshold) and 0 < output_threshold < 1 and
            math.isfinite(maximum_ms) and 0 < maximum_ms <= 1000 and 1 <= expected_trials <= 10000):
        raise ValueError('Invalid capture thresholds/trial count')
    if not path.is_file(): raise ValueError('Capture must be an ordinary file')
    original_hash = digest(path)
    trials = []; frames = 0; armed = True; last_reference = -10**12; above = 0; onset = None; pending = None
    clipped = 0
    with wave.open(str(path), 'rb') as recording:
        rate = recording.getframerate()
        width = recording.getsampwidth()
        if recording.getnchannels() != 2 or width not in (2, 3, 4) or recording.getcomptype() != 'NONE' or not 8000 <= rate <= 192000:
            raise ValueError('Capture must be two-channel signed 16/24/32-bit PCM WAV at 8–192 kHz')
        quiet = deque(maxlen=max(1, round(rate * 0.005)))
        window = round(rate * maximum_ms / 1000)
        gap = max(window, round(rate * 0.1))
        while raw := recording.readframes(4096):
            if len(raw) % (width * 2):
                raise ValueError('Truncated PCM frame')
            if width == 2:
                pairs = struct.iter_unpack('<hh', raw)
            elif width == 4:
                pairs = struct.iter_unpack('<ii', raw)
            else:
                pairs = ((int.from_bytes(raw[i:i+3], 'little', signed=True), int.from_bytes(raw[i+3:i+6], 'little', signed=True)) for i in range(0, len(raw), 6))
            scale = 2 ** (width * 8 - 1)
            for reference, output in pairs:
                ref, value = abs(reference / scale), abs(output / scale)
                if abs(output) >= scale - 1: clipped += 1
                if ref < reference_threshold / 2: armed = True
                if armed and ref >= reference_threshold and frames - last_reference >= gap:
                    if pending is not None:
                        pending['failure'] = 'no output onset before next reference'; trials.append(pending)
                    pending = {'referenceFrame': frames, 'outputFrame': None}
                    if len(quiet) < quiet.maxlen or any(quiet):
                        pending['failure'] = 'output not quiet for 5 ms before reference'
                    last_reference = frames; armed = False; above = 0; onset = None
                if pending is not None:
                    if value >= output_threshold:
                        if above == 0: onset = frames
                        above += 1
                        if above >= 3:
                            pending['outputFrame'] = onset
                            pending['rawSamples'] = onset - pending['referenceFrame']
                            trials.append(pending); pending = None
                    else: above = 0; onset = None
                    if pending is not None and frames - pending['referenceFrame'] > window:
                        pending['failure'] = 'output onset missing within window'; trials.append(pending); pending = None
                if len(trials)>10000: raise ValueError('Capture exceeds the bounded trial limit')
                quiet.append(value >= output_threshold / 2); frames += 1
        if frames != recording.getnframes(): raise ValueError('Capture data ended before its declared length')
    if digest(path) != original_hash: raise ValueError('Capture changed during analysis')
    if pending is not None:
        pending['failure'] = 'capture ended before output onset'; trials.append(pending)
    valid = [x for x in trials if 'failure' not in x and x['outputFrame'] is not None]
    deltas = [x['rawSamples'] for x in valid]
    corrected = None if calibration_samples is None else [x - calibration_samples for x in deltas]
    if corrected is not None and any(x < 0 for x in corrected):
        raise ValueError('Calibration yields a negative interval; check the capture and calibration')
    def summary(values):
        if not values: return None
        rows = sorted(x * 1000 / rate for x in values)
        return {'minimum': rows[0], 'median': statistics.median(rows), 'p95': rows[max(0, math.ceil(len(rows)*0.95)-1)], 'maximum': rows[-1]}
    return {'schemaVersion': 1, 'captureSHA256': original_hash, 'sampleRate': rate, 'captureFrames': frames, 'pcmBits': width * 8, 'clippedOutputSamples': clipped,
            'analysisSHA256': digest(Path(__file__)), 'python': sys.version,
            'thresholds': {'reference': reference_threshold, 'output': output_threshold, 'quietMilliseconds': 5, 'outputConsecutiveFrames': 3},
            'expectedTrials': expected_trials, 'detectedTrials': len(trials), 'validTrials': len(valid), 'trials': trials,
            'status': 'valid_intervals' if len(valid) == expected_trials and len(trials) == expected_trials and clipped == 0 else 'invalid_capture',
            'calibrationSamples': calibration_samples, 'rawIntervalMilliseconds': summary(deltas),
            'correctedIntervalMilliseconds': summary(corrected), 'hardwareQualified': False,
            'scope': 'captured reference-to-output threshold interval; operator must establish MIDI correspondence and calibration uncertainty'}
