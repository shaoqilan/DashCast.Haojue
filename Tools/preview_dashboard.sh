#!/bin/bash
# Optional real-app simulator screenshot; never includes accessory credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun simctl list devices available --json > build/simulator-devices.json
device=$(python3 - <<'PY'
import json
devices=json.load(open('build/simulator-devices.json'))['devices']
matches=[d for runtime, items in devices.items() if 'iOS-18-' in runtime
         for d in items if d.get('isAvailable') and 'iPhone' in d['name']]
if not matches:
    raise SystemExit('No compatible iOS 18 iPhone simulator is installed')
matches.sort(key=lambda d: ('iPhone 16' not in d['name'], d['name']))
print(matches[0]['udid'])
PY
)
# 冷启动与编译并行，避免安装后尚未来得及截图就达到步骤时限。
xcrun simctl boot "$device" 2>/dev/null || true
xcodebuild -project TDSCarKit.xcodeproj -scheme TDSCarKit -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/PreviewDerived CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  TDS_WIFI_NAME_DETECTION=NO ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO build > build/preview-build.log 2>&1
xcrun simctl bootstatus "$device" -b
xcrun simctl status_bar "$device" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState charged --batteryLevel 100
xcrun simctl install "$device" build/PreviewDerived/Build/Products/Debug-iphonesimulator/TDSCarKit.app
xcrun simctl launch "$device" local.tds.carkit
sleep 4
xcrun simctl io "$device" screenshot build/dashboard-preview.png
for page in applications music; do
  xcrun simctl terminate "$device" local.tds.carkit || true
  xcrun simctl launch "$device" local.tds.carkit "-preview-$page"
  sleep 3
  xcrun simctl io "$device" screenshot "build/$page-preview.png"
done
