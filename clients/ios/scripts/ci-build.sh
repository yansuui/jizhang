#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/artifacts build/logs

run_xcodebuild() {
  local log_path="$1"
  shift
  local status=0
  xcodebuild "$@" 2>&1 | tee "$log_path" || status=$?
  if [[ "$status" -ne 0 ]]; then
    printf '\nXcode failed with exit code %s. First compiler diagnostics:\n' "$status"
    if ! python3 scripts/report_build_failure.py "$log_path"; then
      printf 'Could not extract diagnostics; see %s for the full build log.\n' "$log_path" >&2
    fi
    return "$status"
  fi
}

python3 scripts/verify_palette.py
python3 scripts/generate_project.py
plutil -lint Jizhang.xcodeproj/project.pbxproj Jizhang/Info.plist Jizhang/Jizhang.entitlements \
  Jizhang/PrivacyInfo.xcprivacy JizhangWidgets/Info.plist JizhangWidgets/JizhangWidgets.entitlements
xcodebuild -version | tee build/logs/xcode-version.log
xcodebuild -list -project Jizhang.xcodeproj | tee build/logs/project.log

# RUN_TESTS=1 时才启动模拟器、跑测试
run_tests="${RUN_TESTS:-0}"
if [[ "$run_tests" == "1" ]]; then
  simulator_id="$(python3 scripts/select_simulator.py)"
  printf 'Using iPhone simulator %s\n' "$simulator_id"
  run_xcodebuild build/logs/tests.log -project Jizhang.xcodeproj -scheme Jizhang -configuration Debug \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    -derivedDataPath build/SimulatorDerived -resultBundlePath build/TestResults.xcresult \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test

  xcrun xcresulttool export attachments --path build/TestResults.xcresult --output-path build/artifacts/previews
else
  echo 'Skipping simulator tests (RUN_TESTS != 1)'
fi

run_xcodebuild build/logs/device-build.log -project Jizhang.xcodeproj -scheme Jizhang -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DeviceDerived \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY='' \
  CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" build

app_path="$PWD/build/DeviceDerived/Build/Products/Release-iphoneos/Jizhang.app"
test -f "$app_path/Jizhang"
lipo "$app_path/Jizhang" -verify_arch arm64
widget_path="$app_path/PlugIns/JizhangWidgets.appex"
test -f "$widget_path/JizhangWidgets"
lipo "$widget_path/JizhangWidgets" -verify_arch arm64
stage="$(mktemp -d "$PWD/build/ipa.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Payload" build/artifacts/widgets
staged_app="$stage/Payload/Jizhang.app"
staged_widget="$staged_app/PlugIns/JizhangWidgets.appex"
ditto "$app_path" "$staged_app"
ditto -c -k --keepParent "$stage/Payload" build/artifacts/Jizhang-unsigned.ipa

# A completely unsigned Mach-O has no entitlements for a local signer to discover.
# Preserve both requests in a second, ad-hoc signed copy. The installer must still
# provision the group and sign both targets for the device using the user's team.
codesign --force --sign - --timestamp=none --entitlements JizhangWidgets/JizhangWidgets.entitlements "$staged_widget"
codesign --force --sign - --timestamp=none --entitlements Jizhang/Jizhang.entitlements "$staged_app"
python3 - "$staged_app" "$staged_widget" <<'PY'
import plistlib, subprocess, sys
from pathlib import Path

for bundle in map(Path, sys.argv[1:]):
    data = subprocess.check_output(['codesign', '--display', '--entitlements', '-', '--xml', str(bundle)])
    groups = plistlib.loads(data).get('com.apple.security.application-groups')
    if groups != ['group.com.yansuu1.jizhang.ios']:
        raise SystemExit(f'{bundle.name} has unexpected App Groups: {groups}')
PY
ditto -c -k --keepParent "$stage/Payload" build/artifacts/widgets/Jizhang-widgets.ipa
(
  cd build/artifacts
  shasum -a 256 Jizhang-unsigned.ipa > SHA256SUMS.txt
  cd widgets
  shasum -a 256 Jizhang-widgets.ipa > SHA256SUMS.txt
)
python3 - <<'PY'
import json, os, plistlib, subprocess
from pathlib import Path
products = Path('build/DeviceDerived/Build/Products/Release-iphoneos')
info = plistlib.loads((products / 'Jizhang.app/Info.plist').read_bytes())
assert info['CFBundleSupportedPlatforms'] == ['iPhoneOS'], info['CFBundleSupportedPlatforms']
widget = plistlib.loads((products / 'Jizhang.app/PlugIns/JizhangWidgets.appex/Info.plist').read_bytes())
assert widget['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension', widget['NSExtension']
assert widget['CFBundlePackageType'] == 'XPC!', widget['CFBundlePackageType']
# An installed extension must carry exactly the app's short version and build number.
assert widget['CFBundleShortVersionString'] == info['CFBundleShortVersionString'], widget
assert widget['CFBundleVersion'] == info['CFBundleVersion'], widget
metadata = {
    'commit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip(),
    'runId': os.environ.get('GITHUB_RUN_ID'),
    'bundleId': info['CFBundleIdentifier'],
    'version': info['CFBundleShortVersionString'],
    'build': info['CFBundleVersion'],
    'minimumOS': info['MinimumOSVersion'],
    'widget': {
        'bundleId': widget['CFBundleIdentifier'],
        'extensionPoint': widget['NSExtension']['NSExtensionPointIdentifier'],
        'build': widget['CFBundleVersion'],
    },
    'signing': 'Sign locally. The unsigned IPA has no entitlements. For App Groups, re-sign widgets/Jizhang-widgets.ipa with matching app and widget profiles.',
    'xcode': subprocess.check_output(['xcodebuild', '-version'], text=True).strip(),
}
Path('build/artifacts/build-metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
PY

# A real simulator launch image, separate from source and unit-test evidence.
if [[ "$run_tests" == "1" ]]; then
  xcrun simctl bootstatus "$simulator_id" -b
  xcrun simctl install "$simulator_id" build/SimulatorDerived/Build/Products/Debug-iphonesimulator/Jizhang.app
  xcrun simctl launch "$simulator_id" com.yansuu1.jizhang.ios
  sleep 3
  xcrun simctl io "$simulator_id" screenshot build/artifacts/launch.png
fi
