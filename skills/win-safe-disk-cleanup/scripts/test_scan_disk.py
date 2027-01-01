import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scan_disk import GIB, compare, main, scan


class ScanTests(unittest.TestCase):
    def test_default_system_drive_and_baseline_rotation(self):
        with tempfile.TemporaryDirectory() as temp:
            state = Path(temp) / 'state'
            argv = ['scan_disk.py', '--state-dir', str(state)]
            current = {'root': 'W:\\', 'folders': {}, 'files': {}, 'free_bytes': 30 * GIB,
                       'file_count': 1, 'skipped_links': 0, 'errors': []}
            with patch.dict(os.environ, SystemDrive='W:'), patch('sys.argv', argv), \
                    patch('sys.stdout', new_callable=io.StringIO), patch('scan_disk.scan') as scanner:
                latest = state / 'latest.json'
                previous = state / 'previous.json'
                report = state / 'latest-report.json'
                for step in (1, 2, 3):
                    snapshot = dict(current, time=str(step), free_bytes=(30 - step) * GIB)
                    scanner.return_value = snapshot
                    main()
                    scanner.assert_called_with('W:\\')
                    self.assertEqual(json.loads(latest.read_text()), snapshot)
                    self.assertEqual(previous.exists(), step > 1)
                    if step > 1:
                        self.assertEqual(json.loads(previous.read_text()), last)
                    summary = json.loads(report.read_text())
                    self.assertEqual(summary['baseline_created'], step == 1)
                    self.assertEqual(summary['previous_scan'], str(step - 1) if step > 1 else None)
                    last = snapshot

                saved = {path: path.read_bytes() for path in (previous, latest, report)}
                scanner.return_value = dict(current, file_count=0, errors=[{'error': 'access denied'}])
                with self.assertRaises(RuntimeError):
                    main()
                for path, content in saved.items():
                    self.assertEqual(path.read_bytes(), content)

    def test_explicit_folder_overrides_system_drive(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / 'folder'
            root.mkdir()
            (root / 'item').write_text('test')
            state = Path(temp) / 'state'
            argv = ['scan_disk.py', '--root', str(root), '--state-dir', str(state)]
            with patch('sys.argv', argv), patch('sys.stdout', new_callable=io.StringIO):
                main()
            snapshot = json.loads((state / 'latest.json').read_text(encoding='utf-8'))
            self.assertEqual(snapshot['root'], str(root))
            self.assertEqual(snapshot['file_count'], 1)

    def test_metadata_and_no_content_mutation(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root/'nested').mkdir()
            personal = root/'nested'/'personal.txt'
            personal.write_bytes(b'preserve this')
            before = personal.stat()
            result = scan(root)
            self.assertEqual(result['file_count'], 1)
            self.assertEqual(result['logical_bytes_scanned'], len(b'preserve this'))
            self.assertEqual(personal.read_bytes(), b'preserve this')
            self.assertEqual(before.st_mtime_ns, personal.stat().st_mtime_ns)
            try:
                (root/'loop').symlink_to(root, target_is_directory=True)
            except OSError:
                pass
            else:
                result = scan(root)
                self.assertEqual(result['file_count'], 1)
                self.assertEqual(result['skipped_links'], 1)

    def test_new_growth_alerts_and_parent_deduplication(self):
        root = os.path.abspath('disk-test-root')
        file = os.path.join(root, 'cache', 'new.bin')
        parent = os.path.dirname(file)
        old = {'root': root, 'files': {}, 'folders': {parent: GIB}, 'free_bytes': 30*GIB}
        now = {'root': root, 'files': {file: 3*GIB}, 'folders': {parent: 4*GIB}, 'free_bytes': 19*GIB}
        result = compare(now, old)
        self.assertEqual([x['path'] for x in result['changes']], [file])
        self.assertEqual(len(result['space_alerts']), 2)
        self.assertEqual(compare(now, now)['changes'], [])
        self.assertTrue(compare(now, None)['baseline_created'])
        changed_root = dict(old, root='different-root')
        with self.assertRaises(ValueError):
            compare(now, changed_root)


if __name__ == '__main__':
    unittest.main()
