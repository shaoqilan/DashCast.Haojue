#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
core_sources=()
while IFS= read -r -d '' file; do
  core_sources+=("$file")
done < <(find "$project_root/Sources/TDSCarKitCore" -name '*.swift' -type f -print0)
work_dir="$(mktemp -d /private/tmp/tds-carkit-audio.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/CarPlay/Media/PlaybackAudioSession.swift" "$project_root/App/Diagnostics/RuntimeDiagnostics.swift" "$project_root/Tools/SmokeTests/Media/PlaybackAudioSessionSmoke.swift" -o "$work_dir/session-test"
"$work_dir/session-test"
python3 - "$work_dir" <<'PY'
import math, struct, sys, wave
from pathlib import Path
for rate in (44100,48000):
    with wave.open(str(Path(sys.argv[1]) / f'{rate}.wav'), 'wb') as f:
        f.setnchannels(2); f.setsampwidth(2); f.setframerate(rate)
        f.writeframes(b''.join(struct.pack('<hh', int(16384*math.sin(2*math.pi*440*i/rate)), int(8192*math.sin(2*math.pi*880*i/rate))) for i in range(rate)))
PY
for rate in 44100 48000; do
  afconvert -f adts -d aac -b 192000 "$work_dir/$rate.wav" "$work_dir/$rate.aac"
done
export CLANG_MODULE_CACHE_PATH=/private/tmp/tds-carkit-native-cache/clang
xcrun clang -c "$project_root/Sources/CTDSCarKitCrypto/TDSCarKitCrypto.c" \
  -I "$project_root/Sources/CTDSCarKitCrypto/include" -o "$work_dir/crypto.o"
# 保留冒烟测试断言的文件与行号，避免优化后只留下 SIGILL。
xcrun swiftc -Onone -g -parse-as-library -swift-version 5 \
  -module-cache-path /private/tmp/tds-carkit-native-cache/swift \
  -import-objc-header "$project_root/Sources/CTDSCarKitCrypto/include/TDSCarKitCrypto.h" \
  "${core_sources[@]}" \
  "$project_root/App/CarPlay/Media/CarPlayAudio.swift" "$project_root/Tools/SmokeTests/Media/AudioDecodeSmoke.swift" \
  "$project_root/App/Instrument/Settings/InstrumentSettings.swift" "$project_root/App/KeepAlive/KeepAliveContext.swift" "$project_root/App/Instrument/Connection/EasyConnWire.swift" \
  "$project_root/App/CarPlay/Connection/AirPlayCredentials.swift" "$project_root/App/CarPlay/Connection/ReceiverConfiguration.swift" \
  "$project_root/App/CarPlay/Connection/CarPlayInfo.swift" "$project_root/Tools/SmokeTests/Instrument/InstrumentSettingsSmoke.swift" \
  "$work_dir/crypto.o" -o "$work_dir/audio-test"
"$work_dir/audio-test" "$work_dir" "$project_root/App/CarPlayIcons"
