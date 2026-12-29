"""Exercise the scaffolding CLI without writing to the real checkout."""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[2] / "tools/new-script.py"


class ScaffoldTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.fixture = Path(directory.name)
        self.tool = self.fixture / "tools/new-script.py"
        self.tool.parent.mkdir()
        shutil.copyfile(TOOL, self.tool)

    def scaffold(self, runtime):
        return subprocess.run(
            [sys.executable, str(self.tool), "example", "--runtime", runtime],
            capture_output=True, text=True,
        )

    def snapshot(self):
        return {
            str(path.relative_to(self.fixture)): path.read_bytes() if path.is_file() else None
            for path in self.fixture.rglob("*")
        }

    def assert_refused(self, message, runtime="python"):
        before = self.snapshot()
        result = self.scaffold(runtime)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"error: {message}\n", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(self.snapshot(), before)

    def assert_scaffolded(self, runtime="python"):
        result = self.scaffold(runtime)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def test_second_runtime_preserves_shared_documentation(self):
        self.assert_scaffolded("bash")
        doc = self.fixture / "docs/scripts/example.md"
        self.assertIn("scripts/bash/example.sh", doc.read_text(encoding="utf-8"))
        original = doc.read_bytes() + b"\nProject-specific usage notes.\n"
        doc.write_bytes(original)

        result = self.assert_scaffolded("python")
        self.assertTrue((self.fixture / "src/python/example/main.py").is_file())
        self.assertTrue((self.fixture / "tests/python/example.test.py").is_file())
        self.assertEqual(doc.read_bytes(), original)
        self.assertIn("kept docs/scripts/example.md", result.stdout)

    def test_existing_source_is_refused(self):
        self.assert_scaffolded()
        self.assert_refused("source directory already exists: src/python/example")

    def test_existing_test_is_not_overwritten(self):
        test = self.fixture / "tests/python/example.test.py"
        test.parent.mkdir(parents=True)
        test.write_text("# Hand-written test\n", encoding="utf-8")
        self.assert_refused("test file already exists: tests/python/example.test.py")

    def test_blocked_documentation_leaves_nothing_behind(self):
        doc = self.fixture / "docs/scripts/example.md"
        doc.mkdir(parents=True)
        self.assert_refused("documentation path is not a file: docs/scripts/example.md")

        doc.rmdir()
        self.assert_scaffolded()

    def test_file_in_place_of_directory_leaves_nothing_behind(self):
        (self.fixture / "docs").write_text("not a directory\n", encoding="utf-8")
        self.assert_refused("not a directory: docs")

    @unittest.skipIf(os.name == "nt" or getattr(os, "geteuid", lambda: 1)() == 0,
                     "directory permissions are not enforced for this user")
    def test_unwritable_directory_leaves_nothing_behind(self):
        docs = self.fixture / "docs/scripts"
        docs.mkdir(parents=True)
        docs.chmod(0o555)
        self.addCleanup(docs.chmod, 0o755)
        self.assert_refused("directory is not writable: docs/scripts")


if __name__ == "__main__":
    unittest.main()
