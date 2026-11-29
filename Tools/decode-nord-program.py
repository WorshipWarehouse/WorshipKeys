#!/usr/bin/env python3
"""Use a separately installed OpenNord checkout to export a local data-only envelope.

No decoder is downloaded, installed or shipped in the StageKeys application.
The temporary executable includes that checkout's AGPL code and is deleted after
use. See Docs/development/NORD-DECODER.md for provenance and distribution limits.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile


def export_program(fork, source, output):
    fork, source, output = map(lambda p: Path(p).resolve(), (fork, source, output))
    if source == output or output.exists():
        raise ValueError('Choose a new output path; existing files are never overwritten.')
    sample = source.suffix.lower() in ('.nsmp', '.nsmp3', '.nsmp4')
    if not source.is_file() or source.stat().st_size > (128_000_000 if sample else 2_000_000):
        raise ValueError('Choose a Nord sample up to 128 MB or a Stage 4 program/preset up to 2 MB.')
    package = json.loads((fork / 'package.json').read_text())
    if package.get('license') != 'AGPL-3.0-or-later':
        raise ValueError('Unexpected OpenNord license metadata; review the checkout first.')
    revision = subprocess.check_output(['git', '-C', str(fork), 'rev-parse', 'HEAD'], text=True).strip()
    dirty = subprocess.check_output(['git', '-C', str(fork), 'status', '--porcelain'], text=True).strip()
    if dirty:
        raise ValueError('Use a clean OpenNord checkout so decoder provenance is reproducible.')
    esbuild = fork / 'node_modules/.bin/esbuild'
    if not esbuild.is_file():
        raise ValueError('OpenNord dependencies must already be installed; this tool never downloads them.')
    raw = source.read_bytes()
    metadata = dict(repository='WorshipWarehouse/opennord', revision=revision, license=package['license'])
    with tempfile.TemporaryDirectory(prefix='uwk-opennord-') as directory:
        directory = Path(directory)
        entry, executable, decoded = [directory / name for name in ['decode.ts', 'decode.mjs', 'decoded.json']]
        def module(name):
            return json.dumps(str(fork / 'src/lib/ns4' / name))
        entry.write_text('''import { readFileSync, writeFileSync } from 'node:fs';
import { ns4Codec } from %s;
import { decodeAllParams } from %s;
import { buildParamMap } from %s;
import { parseNs4Preset } from %s;
import { readNsmp, readNsmpZones, decodeNsmp } from %s;
import { encodeWav } from %s;
import { resolveFactory } from %s;
import { join } from 'node:path';
const bytes = new Uint8Array(readFileSync(process.argv[2]));
function dependencies(layers) {
  const choices = new Map();
  for (const layer of layers) {
    const ext = layer.kind === 'piano' ? 'npno' : layer.kind === 'synth' && layer.source === 'samples' ? 'nsmp4' : null;
    const name = ext === 'npno' ? layer.pianoModelName : layer.sample?.name;
    const match = ext && name ? resolveFactory(name, ext) : null;
    if (match) choices.set(ext + '/' + name, { name, filename: match.filename });
  }
  return [...choices.values()];
}
const sampleOutput = process.argv[4];
const preset = sampleOutput ? null : parseNs4Preset(bytes);
if (sampleOutput) {
  const bank = readNsmp(bytes);
  if (!bank.recognized || bank.pianoLibrary || !bank.checksumValid || !bank.name ||
      bank.strokeCount < 1 || bank.strokeCount > 512) throw new Error('Unsupported Nord sample bank.');
  const zones = readNsmpZones(bytes);
  const strokes = decodeNsmp(bytes);
  if (!zones.length || zones.length > 4096 || strokes.length !== bank.strokeCount)
    throw new Error('Some Nord sample zones or strokes were not decoded.');
  const used = new Set(zones.map(z => z.globalID));
  const ids = new Map();
  let peak = 1, frames = 0;
  for (const stroke of strokes) {
    if (!used.has(stroke.globalID) || ids.has(stroke.globalID) || !stroke.loop ||
        ![1, 2].includes(stroke.channelCount) || stroke.sampleRate < 8000 || stroke.sampleRate > 96000)
      throw new Error('Ambiguous stroke or unsupported sample region.');
    ids.set(stroke.globalID, stroke.index);
    for (const channel of stroke.channels) {
      frames += channel.length;
      if (frames > 100_000_000) throw new Error('Decoded audio exceeds the conversion limit.');
      for (const value of channel) peak = Math.max(peak, Math.abs(value));
    }
  }
  const metadata = strokes.map(stroke => {
    const channels = stroke.channels.map(samples => Float32Array.from(samples, value => 0.8 * value / peak));
    writeFileSync(join(sampleOutput, 'stroke-' + stroke.index + '.wav'), encodeWav(channels, stroke.sampleRate), { flag: 'wx' });
    return { index: stroke.index, frames: channels[0].length, rate: stroke.sampleRate,
      loopStart: stroke.loop.loops ? stroke.loop.loopStart : 0,
      loopEnd: stroke.loop.loops ? stroke.loop.loopEnd : 0 };
  });
  writeFileSync(process.argv[3], JSON.stringify({ name: bank.name, strokes: metadata,
    zones: zones.map(z => ({ stroke: ids.get(z.globalID), root: z.rootKey, low: z.keyLow,
      high: z.keyHigh, velocityLow: z.velLow, velocityHigh: z.velTop })) }));
} else if (preset) {
  const layers = preset.layers.filter(({ model }) => model?.kind === preset.engine).map(({ model }) => ({
    ...model, enabled: true, kbZones: '1111',
  }));
  if (!layers.length) throw new Error('The preset does not contain supported engine sections.');
  const program = { parsed: true, kind: 'preset', activeScene: 'I', layers, preset };
  writeFileSync(process.argv[3], JSON.stringify({ program, parameters: [], factoryDependencies: dependencies(program.layers) }));
} else {
  const { bytes: original, ...program } = ns4Codec.decode(bytes);
  if (!program.parsed || program.kind !== 'program' || !program.layers?.length)
    throw new Error('OpenNord did not recover independently controllable Stage 4 sections.');
  if (Buffer.compare(Buffer.from(original), Buffer.from(bytes))) throw new Error('Decoder changed source bytes.');
  const parameters = decodeAllParams(bytes, buildParamMap());
  writeFileSync(process.argv[3], JSON.stringify({ program, parameters, factoryDependencies: dependencies(program.layers) }));
}
''' % (module('codec.ts'), module('coverage.ts'), module('maps.ts'), module('preset.ts'), module('nsmp.ts'), module('wav.ts'), json.dumps(str(fork / 'src/lib/device/factory.ts'))))
        subprocess.run([str(esbuild), str(entry), '--bundle', '--platform=node', '--format=esm',
                        '--log-level=warning', '--outfile=' + str(executable)], check=True)
        arguments = ['node', str(executable), str(source), str(decoded)]
        if sample:
            arguments.append(str(output.parent))
        subprocess.run(arguments, check=True, timeout=60)
        model = json.loads(decoded.read_text())
    if source.read_bytes() != raw:
        raise ValueError('The source changed during decoding; retry.')
    if sample:
        model['sha256'] = hashlib.sha256(raw).hexdigest()
        with output.open('x') as stream:
            json.dump(model, stream)
        return dict(output=str(output), zones=len(model['zones']))
    envelope = dict(schema='org.universalworshipkeys.opennord.program.v1', model='ns4', decoder=metadata,
                    source=dict(fileName=source.name, sha256=hashlib.sha256(raw).hexdigest(),
                                bytes=__import__('base64').b64encode(raw).decode()), **model)
    envelope['program']['name'] = source.stem
    payload = (json.dumps(envelope, ensure_ascii=False, separators=(',', ':')) + '\n').encode()
    if len(payload) > 16_000_000:
        raise ValueError('Decoded program exceeds the 16 MB envelope limit.')
    # Publish a complete file atomically without replacing existing user data.
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=output.parent, prefix='.uwknord-', delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, output)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return dict(output=str(output), sourceSHA256=envelope['source']['sha256'],
                sections=len(model['program']['layers']), decoder=metadata)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--opennord', required=True, type=Path)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path, help='New .uwknord file')
    args = parser.parse_args()
    print(json.dumps(export_program(args.opennord, args.source, args.output), indent=2))
