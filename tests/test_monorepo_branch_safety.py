"""An FPGA invocation must never switch the enclosing monorepo branch."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import run_flow


class MonorepoBranchSafetyTest(unittest.TestCase):
    def test_fpga_request_preserves_monorepo_branch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'elasticy').mkdir()
            (root / 'elasticy' / 'source.txt').write_text('baseline\n')
            def git(*args):
                return subprocess.check_output(['git', '-C', str(root), *args], text=True).strip()
            git('init', '-b', 'integration')
            git('add', '.')
            git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                'commit', '-m', 'fixture')
            git('branch', 'fpga')
            with patch.object(run_flow, 'REPO_ROOT', root):
                self.assertFalse(run_flow.ensure_elasticy_branch('fpga'))
            self.assertEqual(git('branch', '--show-current'), 'integration')
            self.assertEqual((root / 'elasticy' / 'source.txt').read_text(), 'baseline\n')


if __name__ == '__main__':
    unittest.main()
