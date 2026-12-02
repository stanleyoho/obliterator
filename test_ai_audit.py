from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import ai_audit
from ai_audit import inspect
from test_cleaner import assert_cli_languages


class AiAuditTests(unittest.TestCase):
    def test_cli_lang_option_and_environment(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / "AGENTS.md").write_text("Project rules", encoding="utf-8")
            args = (str(root),)
            english, chinese = assert_cli_languages(
                self, Path(ai_audit.__file__), args,
                "Read-only AI and Automation Inventory", "AI 與自動化產物唯讀盤點",
                json_arguments=(*args, "--format", "json"),
            )
            self.assertEqual(english["matches"][0].keys(), chinese["matches"][0].keys())
            self.assertIn("AI project instructions", english["matches"][0]["reason"])
            self.assertIn("AI 工作指引", chinese["matches"][0]["reason"])

    def test_inventory_preserves_project_scope_and_filters_credentials(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            files = {
                "project/AGENTS.md": b"instructions",
                "project/.playwright-mcp/run.png": b"snapshot",
                "project/.playwright-mcp/credentials.json": b"private",
                "project/.playwright-mcp/storageState.json": b"private",
                "project/.playwright-mcp/cookies.json": b"private",
                "project/.playwright-mcp/token.json": b"private",
                "project/credentials/ai-output.txt": b"private",
                "project/ai-output/report.pdf": b"report",
                "project/ai-output/report (1).pdf": b"report",
                "project/ai-output/report 副本.pdf": b"report",
                "project/ai-output/report-final.pdf": b"finished",
                "project/ai-output/report-定稿.pdf": b"finished",
                "project/ai-output/cert.pem": b"private",
                "project/ai-output/.env": b"private",
                "project/src/component.ts": b"unrelated",
                "project/src/gemini-eval.mjs": b"source",
                "project/build/lib/vendor.Final.jar": b"dependency",
                "project/.playwright-mcp/README.md": b"notes",
                "personal/report.pdf": b"report",
            }
            for name, data in files.items():
                path = root / name
                path.parent.mkdir(exist_ok=True, parents=True)
                path.write_bytes(data)
            (root / "project/ai-output/link.pdf").symlink_to(root / "personal/report.pdf")
            timestamps = {name: (root / name).stat().st_mtime_ns for name in files}
            result = inspect(root)
            matches = {str(Path(row["path"]).relative_to(root)): row for row in result["matches"]}
            self.assertEqual({name: match["category"] for name, match in matches.items()}, {
                "project/AGENTS.md": "keep",
                "project/src/gemini-eval.mjs": "keep",
                "project/.playwright-mcp/README.md": "keep",
                "project/.playwright-mcp/run.png": "temporary",
                "project/ai-output/report.pdf": "review",
                "project/ai-output/report (1).pdf": "review",
                "project/ai-output/report 副本.pdf": "review",
                "project/ai-output/report-final.pdf": "keep",
                "project/ai-output/report-定稿.pdf": "keep",
            })
            self.assertEqual({row["project"] for row in matches.values()}, {str(root / "project")})
            self.assertEqual(len(result["possible_copies"]), 1)
            self.assertEqual({Path(p).name for p in result["possible_copies"][0]["paths"]},
                             {"report.pdf", "report (1).pdf", "report 副本.pdf"})
            for name, data in files.items():
                self.assertEqual((root / name).read_bytes(), data)
                self.assertEqual((root / name).stat().st_mtime_ns, timestamps[name])

    def test_direct_root_inside_a_credentials_folder_is_refused(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve() / "credentials" / "ai-output"
            root.mkdir(parents=True)
            (root / "secret-report.pdf").write_bytes(b"private")
            with self.assertRaisesRegex(ValueError, "protected"):
                inspect(root)

    def test_unmarked_root_groups_direct_files_as_possible_copies(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / "ChatGPT-report.pdf").write_bytes(b"report")
            (root / "ChatGPT-report (1).pdf").write_bytes(b"report")
            result = inspect(root)
            self.assertEqual(len(result["possible_copies"]), 1)
            self.assertEqual(result["possible_copies"][0]["project"], str(root))

    def test_project_name_alone_does_not_make_every_file_an_ai_temporary(self):
        with TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            path = root / "ai-assistant" / "index.py"
            path.parent.mkdir()
            path.write_text("print('hello')")
            self.assertEqual(inspect(root)["matches"], [])


if __name__ == "__main__":
    unittest.main()
