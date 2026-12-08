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
  "$project_root/Sources/TDSCarKitCore/Binary.swift" "$project_root/App/MediaSockets.swift" \
  "$project_root/Tools/MediaTCPSmoke.swift" -o "$work_dir/event-tcp-test"
"$work_dir/event-tcp-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Binary.swift" "$project_root/Sources/TDSCarKitCore/IAP2.swift" \
  "$project_root/Sources/TDSCarKitCore/RouteGuidanceMessages.swift" "$project_root/Sources/TDSCarKitCore/RouteGuidanceLane.swift" \
  "$project_root/Sources/TDSCarKitCore/RouteGuidanceState.swift" "$project_root/App/RouteGuidanceManager.swift" \
  "$project_root/Tools/RouteGuidanceSubscriptionSmoke.swift" -o "$work_dir/route-guidance-test"
"$work_dir/route-guidance-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/InstrumentWiFiWaiter.swift" "$project_root/Tools/InstrumentWiFiWaiterSmoke.swift" \
  -o "$work_dir/wifi-wait-test"
"$work_dir/wifi-wait-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Binary.swift" \
  "$project_root/App/AirPlayCredentials.swift" "$project_root/Tools/WiFiCredentialsSmoke.swift" \
  -o "$work_dir/wifi-credentials-test"
"$work_dir/wifi-credentials-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/Sources/TDSCarKitCore/Binary.swift" "$project_root/Sources/TDSCarKitCore/AccessoryIdentity.swift" \
  "$project_root/App/AccessoryIdentityStore.swift" "$project_root/Tools/AccessoryIdentityStoreSmoke.swift" \
  -o "$work_dir/identity-store-test"
"$work_dir/identity-store-test"
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/EasyConnWire.swift" \
  "$project_root/App/InstrumentDiscovery.swift" "$project_root/Tools/InstrumentDiscoverySmoke.swift" \
  -o "$work_dir/instrument-discovery-test"
"$work_dir/instrument-discovery-test"

xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/DashCastAutomation.swift" "$project_root/Tools/DashCastAutomationSmoke.swift" \
  -o "$work_dir/automation-test"
"$work_dir/automation-test"

xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/InstrumentConnectionOperation.swift" "$project_root/Tools/InstrumentConnectionOperationSmoke.swift" \
  -o "$work_dir/instrument-operation-test"
"$work_dir/instrument-operation-test"
