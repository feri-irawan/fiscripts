"""Exercise the scaffolding CLI without writing to the real checkout."""

import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class ScaffoldVariantTest(unittest.TestCase):
    def test_second_runtime_preserves_shared_documentation(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory)
            tool = fixture / "tools/new-script.py"
            tool.parent.mkdir()
            shutil.copyfile(Path(__file__).resolve().parents[2] / "tools/new-script.py", tool)

            def scaffold(runtime):
                return subprocess.run(
                    [sys.executable, str(tool), "example", "--runtime", runtime],
                    check=True, capture_output=True, text=True,
                )

            scaffold("bash")
            doc = fixture / "docs/scripts/example.md"
            self.assertIn("scripts/bash/example.sh", doc.read_text(encoding="utf-8"))
            original = doc.read_bytes() + b"\nProject-specific usage notes.\n"
            doc.write_bytes(original)

            result = scaffold("python")
            self.assertTrue((fixture / "src/python/example/main.py").is_file())
            self.assertTrue((fixture / "tests/python/example.test.py").is_file())
            self.assertEqual(doc.read_bytes(), original)
            self.assertIn("kept docs/scripts/example.md", result.stdout)


if __name__ == "__main__":
    unittest.main()
