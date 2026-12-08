#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH=/private/tmp/tds-carkit-native-cache/clang
export SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/tds-carkit-native-cache/swift
python3 "$project_root/Tools/validate_project.py"
swift test -c release --disable-sandbox --package-path "$project_root" --scratch-path /private/tmp/tds-carkit-native-tests

work_dir="$(mktemp -d /private/tmp/tds-carkit-event.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Protocol/Binary.swift" "$project_root/App/CarPlay/Media/MediaSockets.swift" \
  "$project_root/Tools/SmokeTests/CarPlay/MediaTCPSmoke.swift" -o "$work_dir/event-tcp-test"
"$work_dir/event-tcp-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Protocol/Binary.swift" "$project_root/Sources/TDSCarKitCore/Accessory/IAP2.swift" \
  "$project_root/Sources/TDSCarKitCore/Navigation/RouteGuidanceMessages.swift" "$project_root/Sources/TDSCarKitCore/Navigation/RouteGuidanceLane.swift" \
  "$project_root/Sources/TDSCarKitCore/Navigation/RouteGuidanceState.swift" "$project_root/App/RouteGuidance/RouteGuidanceManager.swift" \
  "$project_root/Tools/SmokeTests/CarPlay/RouteGuidanceSubscriptionSmoke.swift" -o "$work_dir/route-guidance-test"
"$work_dir/route-guidance-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/Instrument/Connection/InstrumentWiFiWaiter.swift" "$project_root/Tools/SmokeTests/Instrument/InstrumentWiFiWaiterSmoke.swift" \
  -o "$work_dir/wifi-wait-test"
"$work_dir/wifi-wait-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Protocol/Binary.swift" \
  "$project_root/App/CarPlay/Connection/AirPlayCredentials.swift" "$project_root/Tools/SmokeTests/CarPlay/WiFiCredentialsSmoke.swift" \
  -o "$work_dir/wifi-credentials-test"
"$work_dir/wifi-credentials-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Protocol/Binary.swift" "$project_root/Sources/TDSCarKitCore/Accessory/AccessoryIdentity.swift" \
  "$project_root/App/CarPlay/Accessory/AccessoryIdentityStore.swift" "$project_root/Tools/SmokeTests/CarPlay/AccessoryIdentityStoreSmoke.swift" \
  -o "$work_dir/identity-store-test"
"$work_dir/identity-store-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/Instrument/Connection/EasyConnWire.swift" \
  "$project_root/App/Instrument/Connection/InstrumentDiscovery.swift" "$project_root/Tools/SmokeTests/Instrument/InstrumentDiscoverySmoke.swift" \
  -o "$work_dir/instrument-discovery-test"
"$work_dir/instrument-discovery-test"

xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/Automation/DashCastAutomation.swift" "$project_root/Tools/SmokeTests/Automation/DashCastAutomationSmoke.swift" \
  -o "$work_dir/automation-test"
"$work_dir/automation-test"

xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/Instrument/Connection/InstrumentConnectionOperation.swift" "$project_root/Tools/SmokeTests/Instrument/InstrumentConnectionOperationSmoke.swift" \
  -o "$work_dir/instrument-operation-test"
"$work_dir/instrument-operation-test"
