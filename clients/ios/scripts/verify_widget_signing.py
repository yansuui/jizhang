"""Check a locally re-signed Jizhang.app and its widget on macOS before installation."""
import argparse
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import re
import subprocess
from xml.parsers.expat import ExpatError

from verify_ipa import APP, BUNDLE_ID, WIDGET


GROUP = "group." + BUNDLE_ID
GROUPS = "com.apple.security.application-groups"
TEAM = "com.apple.developer.team-identifier"
EXTENSION = Path(WIDGET).relative_to(APP)


class SigningError(Exception):
    """Only fixed diagnostics may be displayed. Tool output can contain personal data."""


def run_tool(tool, *args):
    try:
        result = subprocess.run(["/usr/bin/" + tool, *args], capture_output=True, check=True)
    except FileNotFoundError:
        raise SigningError(f"{tool} is unavailable. Run this check on macOS.") from None
    except (OSError, subprocess.CalledProcessError):
        raise SigningError(f"{tool} failed during {args[0]}") from None
    return result


def read_plist(data):
    try:
        value = plistlib.loads(data)
    except (ValueError, TypeError, OverflowError, plistlib.InvalidFileException, ExpatError):
        raise SigningError("invalid property list") from None
    if not isinstance(value, dict):
        raise SigningError("expected a property list dictionary")
    return value


def check_target(bundle, build, now, *, widget):
    profile_path = bundle / "embedded.mobileprovision"
    if not profile_path.is_file():
        raise SigningError("missing embedded profile, check the locally re-signed copy")
    run_tool("codesign", "--verify", "--strict", bundle)
    display = run_tool("codesign", "--display", "--verbose=4", bundle)
    signed = read_plist(run_tool("codesign", "--display", "--entitlements", "-", "--xml", bundle).stdout)
    profile = read_plist(run_tool("security", "cms", "-D", "-i", profile_path).stdout)
    allowed = profile.get("Entitlements")
    issued = profile.get("CreationDate")
    expiry = profile.get("ExpirationDate")
    # plistlib returns UTC dates without tzinfo by default.
    if not isinstance(issued, datetime) or issued.replace(tzinfo=timezone.utc) > now:
        raise SigningError("profile not yet valid or missing creation date")
    if not isinstance(expiry, datetime) or expiry.replace(tzinfo=timezone.utc) <= now:
        raise SigningError("profile expired or missing expiration date")
    if not isinstance(allowed, dict):
        raise SigningError("missing profile entitlements")

    team = signed.get(TEAM)
    if (not isinstance(team, str) or not re.fullmatch(r"[A-Za-z0-9]{10}", team)
            or ("TeamIdentifier=" + team).encode() not in display.stderr.splitlines()
            or allowed.get(TEAM) != team or profile.get("TeamIdentifier") != [team]):
        raise SigningError("signing team and profile do not match")

    info = read_plist((bundle / "Info.plist").read_bytes())
    if info.get("CFBundleVersion") != str(build):
        raise SigningError("unexpected build number")
    bundle_id = info.get("CFBundleIdentifier")
    app_id = signed.get("application-identifier")
    prefixes = profile.get("ApplicationIdentifierPrefix")
    if (not isinstance(bundle_id, str) or not bundle_id or not isinstance(app_id, str)
            or not isinstance(prefixes, list) or app_id.partition(".")[0] not in prefixes
            or app_id.partition(".")[2] != bundle_id or allowed.get("application-identifier") != app_id):
        raise SigningError("bundle, signed application identifier and profile do not match")

    requested = signed.get(GROUPS)
    permitted = allowed.get(GROUPS)
    if not isinstance(requested, list) or not isinstance(permitted, list):
        raise SigningError("missing App Group in signature or profile")
    if any(not isinstance(group, str) or group not in permitted for group in requested):
        raise SigningError("profile does not authorize the requested App Group")
    # LedgerWidgetSnapshotStore.resolveGroup prefers the original container.
    parent = bundle_id[:-len(".widgets")] if widget and bundle_id.endswith(".widgets") else bundle_id
    candidates = [GROUP]
    if parent == BUNDLE_ID + "." + team:
        candidates.append(GROUP + "." + team)
    for group in candidates:
        if group in requested:
            return team, group, bundle_id
    raise SigningError("no supported App Group in signature")


def verify(app, build):
    now = datetime.now(timezone.utc)

    def check(bundle, label, widget):
        try:
            return check_target(bundle, build, now, widget=widget)
        except OSError:
            raise SigningError(f"{label}: cannot read the bundle") from None
        except SigningError as error:
            raise SigningError(f"{label}: {error}") from None

    team, group, app_id = check(app, "app", False)
    widget_team, widget_group, widget_id = check(app / EXTENSION, "widget", True)
    if not widget_id.startswith(app_id + "."):
        raise SigningError("widget bundle identifier is outside the parent app")
    if team != widget_team or group != widget_group:
        raise SigningError("app and widget need the same signing team and App Group")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to the re-signed Payload/Jizhang.app")
    parser.add_argument("--build", type=int, required=True)
    args = parser.parse_args()
    try:
        verify(args.app.resolve(), args.build)
    except SigningError as error:
        parser.exit(1, f"Widget signing check failed: {error}\n")
    print("App and widget signing checks passed. Verify installation and shared data on the device.")


if __name__ == "__main__":
    main()
