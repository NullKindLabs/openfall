#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

silent="$tmp/silent-16k.wav"
fixture="$tmp/open-calculator.wav"
python3 - "$silent" <<'PY'
import sys, wave
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(b"\0\0" * 8000)
PY
say --file-format=WAVE --data-format=LEI16@16000 -o "$fixture" "Open Calculator"

cat > "$tmp/VoiceSessionHarness.swift" <<'SWIFT'
import Darwin
import Foundation
import Observation

@MainActor final class CallbackSeen {
  var fired = false
}

@MainActor
@main
struct VoiceSessionHarness {
  static func main() async {
    let args = CommandLine.arguments
    guard args.count == 3 else { print("usage: harness <silent.wav> <fixture.wav>"); exit(2) }
    let silent = URL(fileURLWithPath: args[1])
    let fixture = URL(fileURLWithPath: args[2])
    let session = VoiceSession()
    var failures = 0

    func check(_ ok: Bool, _ label: String) {
      print("\(ok ? "PASS" : "FAIL") \(label)")
      if !ok { failures += 1 }
    }
    func trimmed(_ s: String) -> String {
      s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func wait(_ seconds: Double, until ready: @MainActor () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while !ready() {
        if Date() >= end { return false }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
      return true
    }

    // Only the DEBUG file path is used: no live microphone and no network calls.
    session.useParakeet = false
    session.message = ""
    check(!session.isRecording, "starts without live microphone recording")

    let silentFinal = CallbackSeen()
    session.testFile(silent) { _, _ in silentFinal.fired = true }
    check(!session.isRecording, "silent testFile does not start the microphone")
    let silentDone = await wait(60) { !session.isActive && !trimmed(session.message).isEmpty }
    check(silentDone && !trimmed(session.message).isEmpty,
      "silent 16 kHz WAV produces a nonempty error message")
    check(!silentFinal.fired, "silent 16 kHz WAV emits no final transcript")
    print("  message: \(session.message)")

    session.message = ""
    let canceledFinal = CallbackSeen()
    session.testFile(fixture) { _, _ in canceledFinal.fired = true }
    try? await Task.sleep(nanoseconds: 150_000_000)
    session.cancel()
    let canceledIdle = await wait(5) { !session.isActive && !session.isRecording }
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    check(canceledIdle, "cancel clears active and recording state")
    check(!canceledFinal.fired, "cancel prevents the synthetic testFile callback")
    check(!session.isRecording, "cancelled testFile never uses the microphone")

    if failures > 0 {
      print("\(failures) voice session check(s) failed")
      exit(1)
    }
    print("All voice session checks passed")
  }
}
SWIFT

before="$(shasum -a 256 "$silent" "$fixture")"
bin="$tmp/check-voice-session"
swiftc -D DEBUG -swift-version 6 -o "$bin" \
  "$tmp/VoiceSessionHarness.swift" \
  Sources/Openfall/HexTranscriber.swift \
  Sources/Openfall/VoiceSession.swift

status=0
"$bin" "$silent" "$fixture" || status=$?
if [[ ! -f "$silent" || ! -f "$fixture" ]]; then
  echo "FAIL supplied fixture was removed" >&2
  exit 1
fi
after="$(shasum -a 256 "$silent" "$fixture")"
if [[ "$before" != "$after" ]]; then
  echo "FAIL supplied fixture was modified" >&2
  exit 1
fi
(( status == 0 )) || exit "$status"
echo "PASS supplied fixtures preserved"
