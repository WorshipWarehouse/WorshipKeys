#!/usr/bin/env python3
"""On-demand adapter test against an installed, clean OpenNord checkout.

Generates an empty program through the fork API; no factory preset or audio is
read. The generated binary and transient AGPL bundles stay in the scratch dir.
"""
import argparse
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile


def main(fork, output):
    repo = Path(__file__).resolve().parents[1]
    spec = importlib.util.spec_from_file_location('nord_export', repo / 'Tools/decode-nord-program.py')
    bridge = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bridge)
    output.mkdir(parents=True, exist_ok=False)
    source = output / 'Generated.ns4p'
    with tempfile.TemporaryDirectory(prefix='uwk-nord-generator-') as scratch:
        entry, executable = [Path(scratch) / x for x in ['generate.ts', 'generate.mjs']]
        entry.write_text('import {emptyNs4Program} from '+json.dumps(str(fork / 'src/lib/ns4/empty.ts'))+
                         '; import {writeFileSync} from "node:fs"; writeFileSync(process.argv[2],emptyNs4Program());\n')
        subprocess.run([str(fork / 'node_modules/.bin/esbuild'), str(entry), '--bundle', '--platform=node',
                        '--format=esm', '--log-level=warning', '--outfile='+str(executable)], check=True)
        subprocess.run(['node', str(executable), str(source)], check=True)
    envelope = output / 'Generated.uwknord'
    result = bridge.export_program(fork, source, envelope)
    decoded = json.loads(envelope.read_text())
    assert decoded['schema'] == 'org.universalworshipkeys.opennord.program.v1'
    assert decoded['program']['parsed'] and decoded['program']['kind'] == 'program'
    assert len(decoded['program']['layers']) == 7
    assert {x['kind'] for x in decoded['program']['layers']} == {'organ', 'piano', 'synth'}
    assert base64.b64decode(decoded['source']['bytes']) == source.read_bytes()
    assert decoded['source']['sha256'] == hashlib.sha256(source.read_bytes()).hexdigest()
    assert any(p['baseName'] == 'split on/off' for p in decoded['parameters'])
    assert decoded['program']['organFx']
    saved = envelope.read_bytes()
    try:
        bridge.export_program(fork, source, envelope)
        raise AssertionError('Existing output was overwritten')
    except ValueError:
        pass
    assert envelope.read_bytes() == saved
    bad = output / 'Invalid.ns4p'; bad.write_bytes(b'not a Nord program')
    rejected = output / 'Refused.uwknord'
    try:
        bridge.export_program(fork, bad, rejected)
        raise AssertionError('Invalid source was exported')
    except subprocess.CalledProcessError:
        pass
    assert not rejected.exists()
    assert not list(output.glob('.uwknord-*'))
    print('PASS: real OpenNord decoder, seven generated sections, shared organ processing, common splits, exact original bytes, atomic output and no overwrite')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--opennord', type=Path, required=True)
    parser.add_argument('output', type=Path, help='New scratch directory')
    args = parser.parse_args()
    main(args.opennord.resolve(), args.output.resolve())
