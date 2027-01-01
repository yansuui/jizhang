"""Exercise the IPA verifier with small, synthetic archives."""
import hashlib
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

from verify_ipa import APP, BUNDLE_ID, EXTENSION_POINT, WIDGET, verify_artifact


class VerifyIPATests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.commit = "a" * 40
        self.meta = {
            "commit": self.commit, "runId": "123", "build": "7", "version": "0.1.0",
            "minimumOS": "17.0", "bundleId": BUNDLE_ID,
            "widget": {"bundleId": BUNDLE_ID + ".widgets", "extensionPoint": EXTENSION_POINT, "build": "7"},
        }
        self.metadata = self.root / "build-metadata.json"
        self.metadata.write_text(json.dumps(self.meta), encoding="utf-8")
        self.unsigned = self.root / "Jizhang-unsigned.ipa"
        self.widgets = self.root / "widgets/Jizhang-widgets.ipa"
        self.widgets.parent.mkdir()
        self.write_ipa(self.unsigned, signed=False)
        self.write_ipa(self.widgets, signed=True)

    def write_ipa(self, path, *, signed, widget_fields=None, widget_header=None):
        arm64 = bytes.fromhex("cffaedfe0c000001") + bytes(24)
        with zipfile.ZipFile(path, "w") as archive:
            for folder, name in [(APP, "Jizhang"), (WIDGET, "JizhangWidgets")]:
                info = {
                    "CFBundleExecutable": name, "CFBundleSupportedPlatforms": ["iPhoneOS"],
                    "CFBundlePackageType": "APPL", "CFBundleIdentifier": BUNDLE_ID,
                    "CFBundleVersion": "7", "CFBundleShortVersionString": "0.1.0", "MinimumOSVersion": "17.0",
                }
                binary = arm64
                if folder == WIDGET:
                    info.update(CFBundleIdentifier=BUNDLE_ID + ".widgets", CFBundlePackageType="XPC!",
                                NSExtension={"NSExtensionPointIdentifier": EXTENSION_POINT})
                    info.update(widget_fields or {})
                    if widget_header is not None:
                        binary = widget_header
                archive.writestr(folder + "/Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
                archive.writestr(folder + "/" + name, binary)
                if signed:
                    archive.writestr(folder + "/_CodeSignature/CodeResources", b"fixture")
        self.write_manifest(path)

    @staticmethod
    def write_manifest(path):
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        path.with_name("SHA256SUMS.txt").write_text(f"{digest}  {path.name}\n", encoding="utf-8")

    def verify(self):
        return verify_artifact(self.root, self.commit, 123, 7)

    def test_checks_both_packages_and_returns_relative_manifests(self):
        self.assertEqual(self.verify(), {
            path.relative_to(self.root).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in (self.unsigned, self.widgets)
        })

    def archive(self):
        path = self.root / "Jizhang-ios-7.zip"
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
            for member in (self.metadata, self.unsigned, self.widgets, self.root / "SHA256SUMS.txt",
                           self.widgets.parent / "SHA256SUMS.txt"):
                archive.write(member, member.relative_to(self.root))
            archive.writestr("previews/preview.png", b"fixture")
        return path

    def test_checks_actions_zip_without_relying_on_extracted_files(self):
        expected = self.verify()
        path = self.archive()
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        self.unsigned.unlink()
        self.metadata.unlink()
        for supplied in (digest, "sha256:" + digest):
            self.assertEqual(verify_artifact(path, self.commit, 123, 7, archive_sha256=supplied), expected)
        self.assertFalse(self.unsigned.exists())
        self.assertFalse((self.root / "previews").exists())

    def test_requires_archive_digest_before_opening_zip(self):
        path = self.archive()
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        path.write_bytes(b"changed")
        for supplied in (None, digest):
            with self.subTest(supplied=supplied), self.assertRaisesRegex(ValueError, "archive SHA-256"):
                verify_artifact(path, self.commit, 123, 7, archive_sha256=supplied)
        with self.assertRaisesRegex(ValueError, "directory"):
            verify_artifact(self.root, self.commit, 123, 7, archive_sha256=digest)

    def test_rejects_duplicate_metadata_in_zip(self):
        path = self.archive()
        with zipfile.ZipFile(path, "a") as archive, self.assertWarnsRegex(UserWarning, "Duplicate name:"):
            archive.writestr(self.metadata.name, self.metadata.read_bytes())
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        with self.assertRaisesRegex(ValueError, "duplicate"):
            verify_artifact(path, self.commit, 123, 7, archive_sha256=digest)

    def test_valid_archive_digest_does_not_replace_package_checks(self):
        self.write_ipa(self.widgets, signed=False)
        path = self.archive()
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        with self.assertRaisesRegex(ValueError, "signing layout"):
            verify_artifact(path, self.commit, 123, 7, archive_sha256=digest)

    def test_requires_independent_commit_run_and_build(self):
        for commit, run_id, build, key in [
            ("b" * 40, 123, 7, "commit"), (self.commit, 124, 7, "runId"), (self.commit, 123, 8, "build"),
        ]:
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                verify_artifact(self.root, commit, run_id, build)

    def test_rejects_widget_metadata_from_another_build(self):
        self.meta["widget"]["build"] = "6"
        self.metadata.write_text(json.dumps(self.meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "widget.*build"):
            self.verify()

    def test_rejects_modified_archive(self):
        with self.widgets.open("ab") as file:
            file.write(b"changed")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.verify()

    def test_rejects_bad_zip_crc_even_with_matching_manifest(self):
        # ZIP_STORED keeps the synthetic resource bytes uncompressed.
        data = self.widgets.read_bytes().replace(b"fixture", b"damaged", 1)
        self.widgets.write_bytes(data)
        self.write_manifest(self.widgets)
        with self.assertRaisesRegex(ValueError, "corrupt ZIP"):
            self.verify()

    def test_rejects_checksum_for_wrong_filename(self):
        manifest = self.root / "SHA256SUMS.txt"
        manifest.write_text(manifest.read_text().replace(self.unsigned.name, self.widgets.name))
        with self.assertRaisesRegex(ValueError, "filename"):
            self.verify()

    def test_checks_embedded_widget_even_with_matching_digest(self):
        for key, value in [
            ("CFBundleVersion", "6"), ("CFBundleIdentifier", "com.example.widget"),
            ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]), ("NSExtension", {}),
        ]:
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "JizhangWidgets"):
                self.write_ipa(self.unsigned, signed=False, widget_fields={key: value})
                self.verify()

    def test_rejects_incompatible_widget_binary(self):
        self.write_ipa(self.widgets, signed=True, widget_header=bytes.fromhex("cffaedfe07000001"))
        with self.assertRaisesRegex(ValueError, "arm64"):
            self.verify()

    def test_rejects_renamed_unsigned_copy_as_widget_variant(self):
        self.write_ipa(self.widgets, signed=False)
        with self.assertRaisesRegex(ValueError, "signing layout"):
            self.verify()


if __name__ == "__main__":
    unittest.main()
