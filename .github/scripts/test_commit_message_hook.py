"""Offline checks for the shipped commit-message hook."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HOOK = ROOT / ".credit-guard" / "hook_entry.py"
MESSAGE = b"Clarify the request\n\nWhy: Explain the change.\nHow: Add a test.\nTags: None\n"


def run_hook(message):
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "COMMIT_EDITMSG"
        path.write_bytes(message)
        return subprocess.run(
            [sys.executable, str(HOOK), "commit-msg", str(path)],
            cwd=directory,
            capture_output=True,
            text=True,
            check=False,
            timeout=10,
        )


class CommitMessageHook(unittest.TestCase):
    def test_normal_template_passes(self):
        result = run_hook(MESSAGE)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("CREDIT MESSAGE PASS", result.stdout)

    def test_attribution_marker_fails(self):
        result = run_hook(MESSAGE + b"\nCo-authored-by: Example <person@example.invalid>\n")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("credit marker requires review", result.stdout)

    def test_invalid_utf8_fails_closed(self):
        result = run_hook(MESSAGE + b"\xff\n")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("unqualified message encoding", result.stdout)
