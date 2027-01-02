"""Synthetic Apple tool responses. No Apple account, device or signing material required."""
from contextlib import redirect_stderr
from datetime import datetime
from io import StringIO
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import verify_widget_signing as signing


TEAM = "MOCKTEAM01"
GROUP = "group." + signing.BUNDLE_ID


class WidgetSigningTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name) / "Jizhang.app"
        self.widget = self.app / signing.EXTENSION
        self.widget.mkdir(parents=True)
        self.signatures = {}
        self.profiles = {}
        self.teams = {}
        self.target(self.app)
        self.target(self.widget)
        runner = patch("verify_widget_signing.subprocess.run", side_effect=self.run_tool)
        self.run = runner.start()
        self.addCleanup(runner.stop)

    def target(self, bundle, *, team=TEAM, group=GROUP, suffix="", build="99"):
        identifier = signing.BUNDLE_ID + suffix + (".widgets" if bundle == self.widget else "")
        info = {"CFBundleIdentifier": identifier, "CFBundleVersion": build}
        (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
        (bundle / "embedded.mobileprovision").write_bytes(b"example-placeholder")
        entitlements = {
            "application-identifier": team + "." + identifier,
            signing.GROUPS: [group], signing.TEAM: team,
        }
        self.signatures[bundle] = entitlements
        self.teams[bundle] = team
        self.profiles[bundle] = {
            "CreationDate": datetime(2000, 1, 1), "ExpirationDate": datetime(2099, 1, 1),
            "TeamIdentifier": [team], "ApplicationIdentifierPrefix": [team],
            "Entitlements": dict(entitlements),
        }

    def run_tool(self, args, *, capture_output, check):
        self.assertTrue(capture_output and check)
        bundle = args[-1]
        if args[0] == "/usr/bin/security":
            self.assertEqual(args[1:-1], ["cms", "-D", "-i"])
            self.assertEqual(bundle.name, "embedded.mobileprovision")
            return subprocess.CompletedProcess(args, 0, plistlib.dumps(self.profiles[bundle.parent]))
        self.assertEqual(args[0], "/usr/bin/codesign")
        if args[1] == "--verify":
            self.assertIn("--strict", args)
            return subprocess.CompletedProcess(args, 0)
        self.assertEqual(args[1], "--display")
        if "--entitlements" in args:
            return subprocess.CompletedProcess(args, 0, plistlib.dumps(self.signatures[bundle]))
        return subprocess.CompletedProcess(args, 0, b"", f"TeamIdentifier={self.teams[bundle]}\n".encode())

    def test_checks_signatures_and_profiles_on_both_targets(self):
        signing.verify(self.app, 99)
        self.assertEqual([call.args[0][-1] for call in self.run.call_args_list
                          if call.args[0][1] == "--verify"], [self.app, self.widget])

    def test_accepts_matching_team_suffix_on_bundles_and_groups(self):
        for bundle in (self.app, self.widget):
            self.target(bundle, suffix="." + TEAM, group=GROUP + "." + TEAM)
        signing.verify(self.app, 99)

    def test_requires_local_provisioning_even_with_matching_declarations(self):
        (self.widget / "embedded.mobileprovision").unlink()
        with self.assertRaisesRegex(signing.SigningError, "widget: missing embedded profile"):
            signing.verify(self.app, 99)

    def test_rejects_a_missing_grant_on_either_side(self):
        for bundle in (self.app, self.widget):
            with self.subTest(bundle.name), self.assertRaisesRegex(signing.SigningError, "does not authorize"):
                self.profiles[bundle]["Entitlements"][signing.GROUPS] = []
                signing.verify(self.app, 99)
            self.target(bundle)

    def test_rejects_a_different_signing_team(self):
        self.target(self.widget, team="MOCKTEAM02")
        with self.assertRaisesRegex(signing.SigningError, "same signing team"):
            signing.verify(self.app, 99)

    def test_team_in_signed_code_must_match_the_claimed_team(self):
        self.teams[self.app] = "MOCKTEAM02"
        with self.assertRaisesRegex(signing.SigningError, "app: signing team"):
            signing.verify(self.app, 99)

    def test_app_identifier_prefix_may_differ_from_the_team_but_must_match_the_profile(self):
        self.profiles[self.app]["ApplicationIdentifierPrefix"] = ["fixture"]
        with self.assertRaisesRegex(signing.SigningError, "application identifier"):
            signing.verify(self.app, 99)
        self.signatures[self.app]["application-identifier"] = "fixture." + signing.BUNDLE_ID
        self.profiles[self.app]["Entitlements"] = dict(self.signatures[self.app])
        signing.verify(self.app, 99)

    def test_rejects_different_preferred_containers(self):
        for bundle in (self.app, self.widget):
            self.target(bundle, suffix="." + TEAM, group=GROUP + "." + TEAM)
        self.signatures[self.app][signing.GROUPS] = [GROUP, GROUP + "." + TEAM]
        self.profiles[self.app]["Entitlements"][signing.GROUPS] = [GROUP, GROUP + "." + TEAM]
        with self.assertRaisesRegex(signing.SigningError, "same signing team and App Group"):
            signing.verify(self.app, 99)

    def test_rejects_unrecognized_groups_even_if_authorized(self):
        self.target(self.app, group=GROUP + "." + TEAM)
        with self.assertRaisesRegex(signing.SigningError, "no supported App Group"):
            signing.verify(self.app, 99)

    def test_rejects_wrong_profile_and_build(self):
        self.profiles[self.widget]["Entitlements"]["application-identifier"] = "example-placeholder"
        with self.assertRaisesRegex(signing.SigningError, "application identifier"):
            signing.verify(self.app, 99)
        self.target(self.widget, build="98")
        with self.assertRaisesRegex(signing.SigningError, "widget: unexpected build"):
            signing.verify(self.app, 99)

    def test_rejects_an_expired_profile(self):
        self.profiles[self.app]["ExpirationDate"] = datetime(2000, 1, 1)
        with self.assertRaisesRegex(signing.SigningError, "app: profile expired"):
            signing.verify(self.app, 99)

    def test_rejects_a_future_profile(self):
        self.profiles[self.widget]["CreationDate"] = datetime(2098, 1, 1)
        with self.assertRaisesRegex(signing.SigningError, "widget: profile not yet valid"):
            signing.verify(self.app, 99)

    def test_rejects_unreadable_bundle_information(self):
        (self.widget / "Info.plist").write_bytes(b"example-placeholder")
        with self.assertRaisesRegex(signing.SigningError, "widget: invalid property list"):
            signing.verify(self.app, 99)

    def test_reports_unavailable_apple_tools(self):
        self.run.side_effect = FileNotFoundError()
        with self.assertRaisesRegex(signing.SigningError, "codesign is unavailable"):
            signing.verify(self.app, 99)

    def test_tool_failure_is_nonzero_and_does_not_echo_diagnostics(self):
        self.run.side_effect = subprocess.CalledProcessError(1, "codesign", stderr=b"example-placeholder")
        errors = StringIO()
        with patch("sys.argv", ["verify", str(self.app), "--build", "99"]), redirect_stderr(errors):
            with self.assertRaises(SystemExit) as caught:
                signing.main()
        self.assertEqual(caught.exception.code, 1)
        self.assertIn("app: codesign failed", errors.getvalue())
        self.assertNotIn("example-placeholder", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
