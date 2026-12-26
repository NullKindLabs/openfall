#!/usr/bin/env bash
# Offline voice session and local speech contract checks (no microphone, no Hex, no network).
# Runs the Swift 6 test suite when `swiftc` is available; falls back to the Python offline suite on
# Linux environments without a Swift toolchain.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "note: swiftc is not installed on $(uname -s); running offline Python speech verification suite" >&2
  exec "$root/scripts/check-voice-offline.sh"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

silent="$tmp/silent-16k.wav"
fixture="$tmp/open-calculator.wav"
python3 - "$silent" "$fixture" <<'PY'
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(b"\0\0" * 8000)

# Synthetic non-empty 16 kHz mono PCM WAV with an extra chunk (matches AVAudioRecorder / say shape).
pcm = b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / 16000))) for i in range(8000))
fmt = struct.pack("<HHIIHH", 1, 1, 16000, 32000, 2, 16)
junk = b"JUNK" + struct.pack("<I", 4) + b"\0\0\0\0"
fmt_chunk = b"fmt " + struct.pack("<I", len(fmt)) + fmt
data_chunk = b"data" + struct.pack("<I", len(pcm)) + pcm
riff = b"WAVE" + junk + fmt_chunk + data_chunk
with open(sys.argv[2], "wb") as f:
    f.write(b"RIFF" + struct.pack("<I", len(riff)) + riff)
PY

if command -v say >/dev/null 2>&1; then
  say --file-format=WAVE --data-format=LEI16@16000 -o "$fixture" "Open Calculator"
fi

before="$(shasum -a 256 "$silent" "$fixture" 2>/dev/null || sha256sum "$silent" "$fixture")"
bin="$tmp/check-voice-session"
swiftc -D DEBUG -swift-version 6 -o "$bin" \
  "$root/Tests/SpeechTests/WindwakeSpeechTests.swift" \
  "$root/Sources/Openfall/LocalSpeech.swift" \
  "$root/Sources/Openfall/VoiceSession.swift" \
  "$root/Sources/Openfall/SpokenResponse.swift" \
  "$root/Sources/Openfall/VoiceText.swift" \
  "$root/Sources/Openfall/VoiceLanguage.swift" \
  "$root/Sources/Openfall/VoiceDictionary.swift" \
  "$root/Sources/Openfall/VoiceFollowUp.swift" \
  "$root/Sources/Openfall/VoicePerformance.swift"

status=0
"$bin" "$silent" "$fixture" || status=$?
if [[ ! -f "$silent" || ! -f "$fixture" ]]; then
  echo "FAIL supplied fixture was removed" >&2
  exit 1
fi
after="$(shasum -a 256 "$silent" "$fixture" 2>/dev/null || sha256sum "$silent" "$fixture")"
if [[ "$before" != "$after" ]]; then
  echo "FAIL supplied fixture was modified" >&2
  exit 1
fi
(( status == 0 )) || exit "$status"
echo "PASS supplied fixtures preserved"
