"""Portable checks for failure reporting; these do not compile an iOS app."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from report_build_failure import MAX_ERRORS, MAX_LENGTH, annotation, first_errors

SCRIPTS = Path(__file__).resolve().parent


class BuildDiagnosticsTests(unittest.TestCase):
    def test_extracts_source_and_tool_errors_before_failure_summary(self):
        lines = [
            "SwiftCompile normal arm64 Compiling Sample.swift\n",
            "/workspace/Sample.swift:8:5: error: cannot convert value\n",
            "xcodebuild: error: build failed\n",
            "** BUILD FAILED **\n",
            "The following build commands failed:\n",
            "SwiftCompile " + " /workspace/Sample.swift" * 100 + "\n",
        ]
        self.assertEqual(first_errors(lines), [lines[1].strip(), lines[2].strip()])

    def test_deduplicates_and_removes_terminal_colour(self):
        message = "/workspace/Sample.swift:8:5: error: invalid argument"
        self.assertEqual(first_errors(["\033[31m" + message + "\033[0m\n", message]), [message])

    def test_limits_output_without_reading_the_entire_log(self):
        def lines():
            for index in range(MAX_ERRORS):
                yield f"Sample.swift:{index}: error: " + "x" * (MAX_LENGTH * 2)
            self.fail("Should stop after the first errors")

        errors = first_errors(lines())
        self.assertEqual(len(errors), MAX_ERRORS)
        self.assertTrue(all(len(message) == MAX_LENGTH for message in errors))

    def test_escapes_annotation_control_characters(self):
        self.assertEqual(annotation("error: 80%\r\n::warning::text"),
                         "::error title=Xcode build failed::error: 80%25%0D%0A::warning::text")

    def test_non_compiler_failure_has_no_invented_diagnostic(self):
        self.assertEqual(first_errors(["** BUILD FAILED **", "Process completed with exit code 65"]), [])

    def test_device_and_simulator_failures_keep_exit_code_and_complete_log(self):
        for run_tests, log_name in [("0", "device-build.log"), ("1", "tests.log")]:
            with self.subTest(run_tests=run_tests), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                scripts = root / "scripts"
                scripts.mkdir()
                for name in ["ci-build.sh", "report_build_failure.py"]:
                    shutil.copyfile(SCRIPTS / name, scripts / name)
                for name in ["verify_palette.py", "generate_project.py"]:
                    (scripts / name).write_text("", encoding="utf-8")
                (scripts / "select_simulator.py").write_text("print('mock-simulator')\n", encoding="utf-8")
                binaries = root / "bin"
                binaries.mkdir()
                (binaries / "plutil").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                (binaries / "xcodebuild").write_text(
                    "#!/bin/sh\n"
                    "case \"$1\" in\n"
                    "  -version|-list) exit 0 ;;\n"
                    "esac\n"
                    "echo '/workspace/Sample.swift:8:5: error: mock compilation failure'\n"
                    "echo '** BUILD FAILED **'\n"
                    "echo 'The following build commands failed:'\n"
                    "exit 65\n", encoding="utf-8")
                for path in binaries.iterdir():
                    path.chmod(0o755)
                result = subprocess.run(["bash", str(scripts / "ci-build.sh")],
                                        env={**os.environ, "RUN_TESTS": run_tests,
                                             "PATH": str(binaries) + os.pathsep + os.environ["PATH"]},
                                        capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
                log = root / "build/logs" / log_name
                self.assertIn("** BUILD FAILED **", log.read_text(encoding="utf-8"))
                self.assertIn("::error title=Xcode build failed::/workspace/Sample.swift:8:5: error:", result.stdout)
                self.assertGreater(result.stdout.rfind("::error title="), result.stdout.rfind("The following build commands failed:"))
                self.assertFalse((root / "build/artifacts/Jizhang-unsigned.ipa").exists())


if __name__ == "__main__":
    unittest.main()
