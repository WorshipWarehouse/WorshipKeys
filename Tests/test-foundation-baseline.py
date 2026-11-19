"""Safety and evidence regressions for the executable foundation baseline."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

repo = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('foundation', repo / 'Tests/verify-foundation.py')
foundation = importlib.util.module_from_spec(spec)
spec.loader.exec_module(foundation)


class BaselineTests(unittest.TestCase):
    def test_rejects_checkout_output_existing_evidence_and_symlink_alias(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / 'repo'; source.mkdir()
            existing = root / 'evidence'; existing.mkdir()
            alias = root / 'alias'; alias.symlink_to(source, target_is_directory=True)
            for output in [source, source / 'build', existing, alias / 'build']:
                with self.assertRaises(ValueError):
                    foundation.output_directory(source, output)
            self.assertEqual(foundation.output_directory(source, root / 'new'), (root / 'new').resolve())

    def test_fixture_and_app_data_environment_is_not_inherited(self):
        with patch.dict(os.environ, {'STAGEKEYS_PIANO_PRESET': '/private/sample',
                                    'STAGEKEYS_DATA_DIR': '/personal',
                                    'STAGEKEYS_EXS_ROOT': '/private',
                                    'GITHUB_STEP_SUMMARY': '/external'}):
            env = foundation.isolated_environment(Path('/isolated'))
        self.assertNotIn('STAGEKEYS_PIANO_PRESET', env)
        self.assertNotIn('STAGEKEYS_EXS_ROOT', env)
        self.assertNotIn('GITHUB_STEP_SUMMARY', env)
        self.assertEqual(env['STAGEKEYS_DATA_DIR'], '/isolated/isolated-user-data')

    def run_result(self, returncode=0, records=None, error=None):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            if records is not None:
                (root / 'library').mkdir()
                (root / 'library/results.json').write_text(json.dumps(records))
            with patch.object(foundation.subprocess, 'run', side_effect=error,
                              return_value=subprocess.CompletedProcess([], returncode)):
                return foundation.run_check('library', ['test'], root, root, {}, timeout=1)

    def test_skips_are_not_reported_as_exercised_passes(self):
        result = self.run_result(records=[{'status': 'passed'}, {'status': 'skipped'}])
        self.assertEqual(result['status'], 'passed-with-skips')
        self.assertEqual(result['counts'], {'passed': 1, 'skipped': 1, 'failed': 0})

    def test_failures_timeouts_and_missing_results_cannot_pass(self):
        for kwargs in [dict(returncode=2), dict(records=[]),
                       dict(records=[{'status': 'failed'}]), dict(records=[{'status': 'unknown'}]),
                       dict(records={'status': 'passed'}), dict(records=[{'status': []}]), dict(records=None),
                       dict(error=subprocess.TimeoutExpired(['test'], 1))]:
            self.assertEqual(self.run_result(**kwargs)['status'], 'failed')

    def test_inventory_is_derived_from_tracked_project_and_plan(self):
        data = foundation.inventory(repo)
        self.assertIn('13.0', data['targets']['macOS'])
        self.assertEqual(data['files']['LICENSE'], data['files']['Licenses/StageKeys-MIT.txt'])
        self.assertGreater(data['libraryPlan']['swiftTests'], 100)
        self.assertEqual(len(data['trackedInputsSHA256']), 64)


if __name__ == '__main__':
    unittest.main()
