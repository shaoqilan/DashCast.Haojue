#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
work_dir="$(mktemp -d /private/tmp/tds-carkit-easyconn.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/Instrument/Connection/EasyConnWire.swift" "$project_root/App/Instrument/Connection/EasyConnSender.swift" "$project_root/App/Diagnostics/RuntimeDiagnostics.swift" \
  "$project_root/App/CarPlay/Media/H264SampleBufferBuilder.swift" \
  "$project_root/App/CarPlay/Media/H264FrameDecoder.swift" \
  "$project_root/App/Instrument/Video/InstrumentVideoTranscoder.swift" "$project_root/Sources/TDSCarKitCore/Instrument/InstrumentVideoProfile.swift" \
  "$project_root/App/Instrument/Video/InstrumentButtonBadge.swift" "$project_root/Sources/TDSCarKitCore/CarPlay/CarPlayButtonMapping.swift" \
  "$project_root/Sources/TDSCarKitCore/CarPlay/CarPlayShortcut.swift" \
  "$project_root/Sources/TDSCarKitCore/Instrument/InstrumentWeather.swift" \
  "$project_root/Sources/TDSCarKitCore/Media/H264BitstreamInfo.swift" \
  "$project_root/Sources/TDSCarKitCore/Media/AnnexB.swift" "$project_root/Sources/TDSCarKitCore/Protocol/Binary.swift" \
  "$project_root/App/Instrument/Video/PlaceholderVideoFrame.swift" \
  "$project_root/Tools/SmokeTests/Instrument/EasyConnSmoke.swift" -o "$work_dir/easyconn-probe"
python3 "$project_root/Tools/test_easyconn.py" "$work_dir/easyconn-probe" "$work_dir"
