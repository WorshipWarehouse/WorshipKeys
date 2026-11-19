# AudioBox USB 96 / Alesis capture procedure

Refs #37. This procedure prepares a measurement; no wired latency or live-rig
soak has been measured by creating it. Read-only enumeration found an AudioBox
USB 96 and a MIDI source named “Alesis Prestige”. Firmware, calibration and the
physical wiring remain unverified. The owner confirmed no capture is recorded yet.

## Choose the measurement before wiring

A stereo recording needs two simultaneous signals:

- Channel 1: a calibrated reference marker for a precisely stated event, such as
  a measurement fixture's documented MIDI-note transmission edge.
- Channel 2: the application's actual analog output through a level-compatible
  capture path.

An interface plus a keyboard does not itself provide that reference marker.
A DAW grid click, a mouse press, a software note's requested time or a recording
start time is not an independently calibrated physical key/MIDI event. A key-tap
microphone can support an exploratory contact-to-sound observation, but its
mechanical/acoustic timing and uncertainty must be reported; it cannot silently
become calibrated MIDI-to-audio latency. MIDI-transmission-to-audio also excludes
key travel/velocity scanning unless the reference actually measures those stages.

If there is no documented reference fixture and level-compatible capture path,
stop at the software measurements. Leave physical latency unknown rather than
subtracting a guessed USB or interface delay.

## AudioBox routing precautions

The AudioBox USB 96 front inputs are mic/instrument inputs. Its manual warns
against feeding line-level outputs directly into the instrument inputs. Use a
properly documented level-matching/DI/attenuation path or a recorder with suitable
line inputs; do not connect the AudioBox line outputs straight into its front
instrument jacks. Start with monitoring levels down and phantom power off while
rewiring. Follow the reference/DI device's own electrical and power requirements.
See the [PreSonus owner’s manual, section 2.1](https://pae-web.presonusmusic.com/downloads/products/pdf/AudioBoxUSB96_OwnersManual_EN_29122021.pdf)
and [PreSonus line-level connection guidance](https://support.presonus.com/hc/en-us/articles/210044713-AudioBox-Series-Connecting-line-level-audio-source).

Disable software input monitoring on capture tracks and set the AudioBox Mixer
toward Playback for software playback, so captured input is not fed back into the
same output. Verify the routing at low level before a trial. Do not send raw MIDI
voltages, arbitrary electrical pulses or phantom power into an undocumented path.

## Record a clean baseline

1. Record the Mac model/architecture/RAM, macOS build, application revision and
   executable hash, Alesis model/firmware, USB versus DIN route, and AudioBox
   driver/firmware. Unknown fields stay unknown. Select exactly one keyboard MIDI
   route so USB and DIN do not double-trigger. Mute the keyboard's internal audio
   if it would contaminate the capture; verify MIDI still reaches the application.
2. Use a separate blank laboratory session/data directory, not the worship
   setlist. Choose one authorized/generated short-attack sound. Record its file
   hash, envelope/velocity/gain settings, processing and application output route.
   Disable arpeggiation/sequencing, sustain, tonic and click for the baseline.
   Do not substitute the offline harness's rendered files for a physical capture.
3. Set 48 kHz and the first declared buffer size, 128 frames. Recheck the actual
   device/buffer after opening the recorder: another audio client can change it.
   Record with both channels on the same capture clock. Do not enable noise gates,
   normalization, limiting, time alignment or resampling in the capture path.
4. Record stereo signed PCM WAV at 16, 24 or 32 integer bits. Channel 1 is the
   reference, channel 2 the output. Float WAV is not accepted by the analyzer.
   Keep the untouched original. Set gains with headroom and no clip indicators.
5. Calibrate the *whole differential capture/reference path* using a known common
   event and the measurement fixture's documented delay. Record the calibration
   raw-file hash, method, signed sample offset and uncertainty. The correction
   is `corrected = raw interval - calibration offset`. A positive offset means
   the raw interval reads too long. Channel skew alone is insufficient when the
   reference marker has its own unknown latency. Do not enter zero merely because
   calibration is unavailable.
6. Capture at least 20 isolated middle-C (MIDI note 60) trials, about one second
   apart, with fixed/documented velocity. Release fully between trials. Keep at
   least 5 ms of quiet output before each reference and at least 100 ms after the
   final expected response. Save the whole take, including missed/late trials.
7. Repeat at 256 frames with the same sound, gains, reference, capture chain and
   trial procedure. Keep the 128/256 files and records separate. Test the realistic
   layered load separately; a one-sound latency result does not qualify 15 layers.

## Analyze without changing the recording

From the repository, choose a fresh output folder outside the checkout:

```sh
python3 Tools/qualify-mac.py latency /absolute/path/capture.wav /private/tmp/uwk-latency-128 --expected-trials 20
```

This reports **uncorrected** reference/output intervals and leaves calibration
unknown. Once a measured signed integer offset is available, add
`--calibration-samples N`; `N` must come from the calibration record, not a target
latency. Negative corrected intervals are refused.

Default detection uses reference amplitude 0.2, output amplitude 0.01, 5 ms of
prior quiet and three consecutive output-threshold samples. The default response
window is 100 ms. These are full-scale fractions, not dB or interface gain-knob
positions. Declare changed thresholds before evaluating a take; onset threshold,
attack and gain affect the result. The report retains every detected trial,
missing/invalid trials, frame offsets, raw/corrected statistics, clipped output
samples, capture hash and analyzer hash. No resampling or file rewriting occurs.

Inspect each trial in the original waveform against the declared reference.
An `invalid_capture` result is not repaired by averaging only the favorable trials.
A `valid_intervals` result still leaves `hardwareQualified: false`: the operator
must establish reference correspondence, calibration uncertainty, exact rig/build
and the remaining qualification gates. The 10–15 ms target is proposed, not a
measurement or an automatic pass threshold in this tool.

## Eight-hour live-rig qualification

After the short checks and capture pass their declared gates, run eight actual
hours on the declared physical rig/load. Record start/end, wall duration, sample
rate/buffer, instrument/plugin identities, CPU/RSS limits, note/sustain/patch
sequence, recovery actions and listening/capture observations. Record clicks,
missed/stuck notes, non-finite/overload evidence and every interruption. Preserve
raw evidence with hashes. A sleeping, interrupted or fast offline run is not an
eight-hour live-rig soak. Do not mark the rig supported until this record is reviewed.
