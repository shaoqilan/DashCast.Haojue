#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
core_sources=()
while IFS= read -r -d '' file; do
  core_sources+=("$file")
done < <(find "$project_root/Sources/TDSCarKitCore" -name '*.swift' -type f -print0)
work_dir="$(mktemp -d /private/tmp/tds-carkit-listener.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
export CLANG_MODULE_CACHE_PATH=/private/tmp/tds-carkit-native-cache/clang
xcrun clang -c "$project_root/Sources/CTDSCarKitCrypto/TDSCarKitCrypto.c" \
  -I "$project_root/Sources/CTDSCarKitCrypto/include" -o "$work_dir/crypto.o"
xcrun swiftc -O -parse-as-library -swift-version 5 \
  -module-cache-path /private/tmp/tds-carkit-native-cache/swift \
  -import-objc-header "$project_root/Sources/CTDSCarKitCrypto/include/TDSCarKitCrypto.h" \
  "${core_sources[@]}" \
  "$project_root/App/CarPlay/Connection/ReceiverConfiguration.swift" "$project_root/App/CarPlay/Connection/NativeReceiver.swift" \
  "$project_root/App/CarPlay/Connection/AirPlayCredentials.swift" \
  "$project_root/App/CarPlay/Connection/CarPlayInfo.swift" "$project_root/App/CarPlay/Media/CarPlayMediaSession.swift" "$project_root/App/CarPlay/Media/MediaSockets.swift" \
  "$project_root/App/CarPlay/Media/CarPlayExpandVideo.swift" "$project_root/App/CarPlay/Media/H264SampleBufferBuilder.swift" \
  "$project_root/App/CarPlay/Media/H264FrameDecoder.swift" \
  "$project_root/App/CarPlay/Media/CarPlayAudio.swift" "$project_root/App/Diagnostics/RuntimeDiagnostics.swift" \
  "$project_root/Tools/SmokeTests/CarPlay/ListenerSmoke.swift" "$work_dir/crypto.o" -o "$work_dir/listener-test"
"$work_dir/listener-test" "$project_root/.local/Identity"
