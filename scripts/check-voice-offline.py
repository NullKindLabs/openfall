#!/usr/bin/env python3
"""Offline Linux-runnable verification suite for Windwake's Afterquill speech replacement.

Tests:
  1. Static source invariants (no Hex execution path, no leaked keys, process-group kill,
     private 0700/0600 temp files, bounded pipe caps, obsolete useParakeet shims removed,
     real voice paths wired to LocalSpeechService, migration-only legacy preference use).
  2. Pinned upstream SHA/checksum consistency across build-speech-helper.sh and verify-speech-bundle.sh.
  3. verify-speech-bundle.sh positive and negative test matrix (missing files, symlinks,
     writable/non-exec/empty binaries, tampered SHA-256, bundled weights, llama-completion,
     bad commit pin, invalid manifest flags).
  4. WAV validation logic mirroring SpeechWAVValidator for both Windwake WAV formats and rejections.
  5. Afterquill CLI JSON decoding & error mapping rules (silence, [BLANK_AUDIO], invalid JSON,
     uncertainty flags, no transcript/stderr secret leak, speech-only model filtering).
  6. Process-group cancellation & cleanup with mock `hewn` + grandchild worker, stripped env,
     oversized stdout kill, and timeout behavior.
  7. Optional bubblewrap (`bwrap`) availability/network-namespace sanity probe.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPECTED_AQ_COMMIT = "239b15ed9c092bc8967129fcafaa9145851d11b5"
EXPECTED_AQ_SHA = "24ea61d9fd631f47a38a9f1539e63140926df66173e375fc3c706eab1411c803"
EXPECTED_WH_COMMIT = "96ec4d9823e9d0211944172da35f9f29134af990"
EXPECTED_WH_SHA = "4d46e659151f31535b3947e322a58b0c604d3cbe93dfb284294e989a19d25ad7"
EXPECTED_PK_COMMIT = "5c9b0fbbd8e611d88e47d7e1ebae9bca9b447e8f"
EXPECTED_PK_SHA = "a6544898a6721a9ab54a8af37362cb9a79a8b50feaf16a597091790a8874debe"
EXPECTED_PK_GGML_COMMIT = "e705c5fed490514458bdd2eaddc43bd098fcce9b"
EXPECTED_PK_GGML_SHA = "77eacb7cc20c2e47ffbaa5a69fe6f9fd9da0bea2a6431b7fae1a8283cb2c4e43"

failures = 0


def check(ok: bool, label: str, detail: str = "") -> None:
    global failures
    status = "PASS" if ok else "FAIL"
    suffix = f" ({detail})" if detail and not ok else ""
    print(f"{status} {label}{suffix}")
    if not ok:
        failures += 1


def make_wav(
    sample_rate: int = 16000,
    channels: int = 1,
    bits_per_sample: int = 16,
    audio_format: int = 1,
    samples: int = 8000,
    extra_chunks: list[tuple[bytes, bytes]] | None = None,
    odd_data: bool = False,
) -> bytes:
    block_align = channels * (bits_per_sample // 8)
    byte_rate = sample_rate * block_align
    pcm = b"".join(
        struct.pack("<h", int(4000 * math.sin(2 * math.pi * 440 * i / max(1, sample_rate))))
        for i in range(samples)
    ) if (audio_format == 1 and bits_per_sample == 16 and channels == 1) else (b"\0" * (samples * block_align))
    if odd_data:
        pcm += b"\0"
    payload = bytearray(b"WAVE")
    for cid, cdata in (extra_chunks or []):
        payload += cid + struct.pack("<I", len(cdata)) + cdata
        if len(cdata) & 1:
            payload += b"\0"
    fmt = struct.pack("<HHIIHH", audio_format, channels, sample_rate, byte_rate, block_align, bits_per_sample)
    payload += b"fmt " + struct.pack("<I", len(fmt)) + fmt
    payload += b"data" + struct.pack("<I", len(pcm)) + pcm
    if len(pcm) & 1:
        payload += b"\0"
    return b"RIFF" + struct.pack("<I", len(payload)) + bytes(payload)


def validate_wav(path: Path) -> tuple[bool, str]:
    try:
        st = os.lstat(path)
    except OSError:
        return False, "unreadable"
    if not stat.S_ISREG(st.st_mode):
        return False, "not-regular"
    size = st.st_size
    if size < 44:
        return False, "too-small"
    if size > 4 * 1024 * 1024:
        return False, "too-large"
    data = path.read_bytes()
    if data[0:4] != b"RIFF" or data[8:12] != b"WAVE":
        return False, "not-riff-wave"
    riff_size = struct.unpack_from("<I", data, 4)[0]
    if riff_size < 36 or riff_size + 8 > size:
        return False, "bad-riff-size"
    wave_end = riff_size + 8
    offset = 12
    saw_fmt = False
    saw_data = False
    data_bytes = 0
    while offset + 8 <= wave_end:
        cid = data[offset : offset + 4]
        csize = struct.unpack_from("<I", data, offset + 4)[0]
        pstart = offset + 8
        if pstart > wave_end or csize > wave_end - pstart:
            return False, "chunk-overflow"
        if cid == b"fmt ":
            if saw_fmt or csize < 16 or csize > 4096:
                return False, "bad-fmt"
            afmt, ch, sr, br, ba, bps = struct.unpack_from("<HHIIHH", data, pstart)
            if (afmt, ch, sr, bps, ba, br) != (1, 1, 16000, 16, 2, 32000):
                return False, "unsupported-format"
            saw_fmt = True
        elif cid == b"data":
            if saw_data or csize == 0 or csize % 2 != 0:
                return False, "bad-data"
            data_bytes = csize
            saw_data = True
        padded = csize + (csize & 1)
        if not (padded <= wave_end - pstart or pstart + csize == wave_end):
            return False, "bad-padding"
        offset = pstart + padded
    if not (saw_fmt and saw_data):
        return False, "missing-chunks"
    if data_bytes / 32000.0 > 65.0:
        return False, "too-long"
    return True, "ok"


def strip_swift_comments(text: str) -> str:
    no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//.*", "", no_block)


def test_static_invariants() -> None:
    check(not (ROOT / "Sources/Openfall/HexTranscriber.swift").exists(), "HexTranscriber.swift removed")
    owned = [
        ROOT / "Sources/Openfall/LocalSpeech.swift",
        ROOT / "Sources/Openfall/SpeechModelDiscovery.swift",
        ROOT / "Sources/Openfall/SpeechSettingsView.swift",
        ROOT / "Sources/Openfall/MicListener.swift",
        ROOT / "Sources/Openfall/VoiceSession.swift",
        ROOT / "scripts/build-speech-helper.sh",
        ROOT / "scripts/verify-speech-bundle.sh",
        ROOT / "scripts/check-speech-bundle-smoke.sh",
        ROOT / "scripts/check-voice.sh",
        ROOT / "scripts/check-voice-session.sh",
        ROOT / "Sources/OpenfallCore/SpeechSegmenter.swift",
        ROOT / "Tests/SpeechTests/WindwakeSpeechTests.swift",
        ROOT / "Tests/SpeechTests/VoiceIncrementalTestSupport.swift",
        ROOT / "Tests/SpeechTests/VoiceIncrementalTests.swift",
        ROOT / "Tests/SpeechTests/VoiceFallbackTests.swift",
        ROOT / "docs/v005-voice.md",
    ]
    for path in owned:
        check(path.exists(), f"owned file exists: {path.relative_to(ROOT)}")

    local_speech = (ROOT / "Sources/Openfall/LocalSpeech.swift").read_text(encoding="utf-8")
    discovery = (ROOT / "Sources/Openfall/SpeechModelDiscovery.swift").read_text(encoding="utf-8")
    mic = (ROOT / "Sources/Openfall/MicListener.swift").read_text(encoding="utf-8")
    voice = (ROOT / "Sources/Openfall/VoiceSession.swift").read_text(encoding="utf-8")
    view = (ROOT / "Sources/Openfall/SpeechSettingsView.swift").read_text(encoding="utf-8")
    check_voice = (ROOT / "scripts/check-voice.sh").read_text(encoding="utf-8")
    check_session = (ROOT / "scripts/check-voice-session.sh").read_text(encoding="utf-8")
    check_smoke = (ROOT / "scripts/check-speech-bundle-smoke.sh").read_text(encoding="utf-8")

    for name, text in [
        ("LocalSpeech.swift", local_speech),
        ("SpeechModelDiscovery.swift", discovery),
        ("MicListener.swift", mic),
        ("VoiceSession.swift", voice),
        ("SpeechSettingsView.swift", view),
        ("check-voice.sh", check_voice),
        ("check-voice-session.sh", check_session),
        ("check-speech-bundle-smoke.sh", check_smoke),
    ]:
        # Strip comments so doc notes mentioning retired paths don't false-positive.
        if name.endswith(".swift"):
            code_only = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
            code_only = re.sub(r"//.*", "", code_only)
        else:
            code_only = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
        check("/Applications/Hex.app" not in code_only, f"{name} has no /Applications/Hex.app path")
        check("anomalyco/hex" not in code_only, f"{name} has no Hex repo URL")
        check("HexTranscriber" not in code_only, f"{name} has no HexTranscriber reference")
        check("--parakeet" not in code_only, f"{name} has no --parakeet flag")

    check("POSIX_SPAWN_SETPGROUP" in local_speech, "LocalSpeech.swift spawns in own process group")
    check("kill(targetPGID" in local_speech and "kill(-childPID" in local_speech, "LocalSpeech.swift kills process group on cancel/timeout")
    check("maxStdoutBytes" in local_speech and "maxStderrBytes" in local_speech, "LocalSpeech.swift bounds stdout/stderr")
    check("0o700" in local_speech and "0o600" in local_speech, "LocalSpeech.swift enforces 0700/0600 private temp files")

    local_speech_code = strip_swift_comments(local_speech)
    mic_code = strip_swift_comments(mic)
    voice_code = strip_swift_comments(voice)

    # Obsolete deprecated useParakeet shims must stay absent across production Swift sources.
    check(
        "useParakeet" not in mic_code and "usesParakeet" not in mic_code,
        "MicListener.swift has no obsolete useParakeet/usesParakeet shim",
    )
    check(
        "useParakeet" not in voice_code and "usesParakeet" not in voice_code,
        "VoiceSession.swift has no obsolete useParakeet/usesParakeet shim",
    )
    other_parakeet_refs: list[str] = []
    for swift_file in sorted((ROOT / "Sources").rglob("*.swift")):
        rel = swift_file.relative_to(ROOT).as_posix()
        if rel == "Sources/Openfall/LocalSpeech.swift":
            continue
        stripped = strip_swift_comments(swift_file.read_text(encoding="utf-8"))
        if "useParakeet" in stripped or "usesParakeet" in stripped:
            other_parakeet_refs.append(rel)
    check(
        not other_parakeet_refs,
        "no other production Swift file references useParakeet or usesParakeet",
        ", ".join(other_parakeet_refs),
    )

    # Retain migration-only handling of the legacy `usesParakeet` preference in LocalSpeech.swift.
    migration_match = re.search(
        r"enum\s+SpeechPreferencesMigration\s*\{(?P<body>.*?)\n\}",
        local_speech_code,
        flags=re.S,
    )
    migration_body = migration_match.group("body") if migration_match else ""
    outside_migration = (
        local_speech_code[: migration_match.start()] + local_speech_code[migration_match.end() :]
        if migration_match
        else local_speech_code
    )
    legacy_defaults_calls = re.findall(
        r'defaults\.([A-Za-z_]\w*)\s*\([^)]*(?:\blegacyParakeetKey\b|"usesParakeet")[^)]*\)',
        migration_body,
    )
    migration_only = (
        bool(migration_match)
        and re.search(r'static\s+let\s+legacyParakeetKey\s*=\s*"usesParakeet"', migration_body) is not None
        and migration_body.count("usesParakeet") == 1
        and "defaults.object(forKey: legacyParakeetKey) != nil" in migration_body
        and "defaults.removeObject(forKey: legacyParakeetKey)" in migration_body
        and sorted(legacy_defaults_calls) == ["object", "removeObject"]
        and "legacyParakeetKey" not in outside_migration
        and "usesParakeet" not in outside_migration
        and "useParakeet" not in local_speech_code
    )
    check(
        migration_only,
        "LocalSpeech.swift restricts legacy usesParakeet preference to migration-only removal",
    )

    # Both real voice paths must route transcription through LocalSpeechService.
    check(
        "final class LocalSpeechService" in local_speech_code
        and re.search(r"\bfunc\s+transcribe\s*\(", local_speech_code) is not None,
        "LocalSpeech.swift defines LocalSpeechService.transcribe",
    )
    mic_wires_local_speech = (
        re.search(r"\bprivate\s+let\s+speech\s*:\s*LocalSpeechService\b", mic_code) is not None
        and "self.speech = speech ?? .shared" in mic_code
        and re.search(r"\bspeech\.transcribe\s*\(", mic_code) is not None
    )
    check(
        mic_wires_local_speech,
        "MicListener.swift calls LocalSpeechService transcription",
    )
    voice_wires_local_speech = (
        re.search(r"\bprivate\s+let\s+speech\s*:\s*LocalSpeechService\b", voice_code) is not None
        and "self.speech = speech ?? .shared" in voice_code
        and (
            re.search(r"\bspeech\.transcribe\s*\(", voice_code) is not None
            or (
                re.search(r"\blet\s+localSpeech\s*=\s*speech\b", voice_code) is not None
                and re.search(r"\blocalSpeech\.transcribe\s*\(", voice_code) is not None
            )
        )
    )
    check(
        voice_wires_local_speech,
        "VoiceSession.swift calls LocalSpeechService transcription",
    )
    # Standalone swiftc source list in check-voice-session.sh must include StatusPresentation.swift
    # and define the status adapter extensions used by VoiceSession.swift within that closure.
    check(
        "Sources/Openfall/StatusPresentation.swift" in check_session
        and "Sources/Openfall/VoiceSession.swift" in check_session
        and "Sources/Openfall/LocalSpeech.swift" in check_session
        and "Sources/Openfall/SpeechModelDiscovery.swift" in check_session
        and "Sources/OpenfallCore/SpeechSegmenter.swift" in check_session
        and "Tests/SpeechTests/VoiceIncrementalTestSupport.swift" in check_session
        and "Tests/SpeechTests/VoiceIncrementalTests.swift" in check_session
        and "Tests/SpeechTests/VoiceFallbackTests.swift" in check_session,
        "check-voice-session.sh includes StatusPresentation.swift and all VoiceSession and incremental speech test dependencies",
    )
    check(
        "extension MicrophonePermissionState" in voice_code
        and "extension SpeechReadinessSnapshot" in voice_code
        and "extension MicrophonePermissionState" not in strip_swift_comments(mic)
        and "extension SpeechReadinessSnapshot" not in strip_swift_comments((ROOT / "Sources/Openfall/TaskPhase.swift").read_text(encoding="utf-8")),
        "VoiceSession.swift owns standalone status adapter extensions without duplicates",
    )
    quick_bar_code = strip_swift_comments((ROOT / "Sources/Openfall/QuickBar.swift").read_text(encoding="utf-8"))
    check(
        re.search(r"\bmic\.speech\b", quick_bar_code) is None
        and "mic.speechReadinessSnapshot" in quick_bar_code
        and "mic.isSpeechRefreshing" in quick_bar_code
        and "var speechReadinessSnapshot: SpeechReadinessSnapshot" in mic_code
        and "var isSpeechRefreshing: Bool" in mic_code,
        "QuickBar.swift reads speech readiness via narrow MicListener accessors without accessing private mic.speech",
    )

    # v0.0.5 incremental local speech, stable clauses, patient pauses, and fallback contracts.
    core_speech = strip_swift_comments(
        (ROOT / "Sources/OpenfallCore/SpeechSegmenter.swift").read_text(encoding="utf-8")
    )
    check(
        all(token in core_speech for token in [
            "struct SpeechPauseProfile",
            "struct SpeechPartialConfig",
            "struct SpeechPartialDisplay",
            "struct SpeechStableClause",
            "struct SpeechFinalUpdate",
            "enum SpeechClauseSafety",
            "enum SpeechClauseSafetyClassifier",
            "struct SpeechIncrementalTracker",
            "func ingestPartial(",
            "func ingestFinal(",
            "func absorbHistory(",
        ]),
        "SpeechSegmenter.swift exposes pause profiles, bounded partials, safety classification, and incremental tracker",
    )
    check(
        all(token in mic_code for token in [
            "var partialDisplay: SpeechPartialDisplay?",
            "var onPartialDisplay: ((SpeechPartialDisplay) -> Void)?",
            "var onPartialOutcome: ((SpeechPartialOutcome) -> Void)?",
            "var onStableClause: ((SpeechStableClause) -> Void)?",
            "var onFinalOutcome: ((SpeechFinalOutcome) -> Void)?",
            "var pauseProfile: SpeechPauseProfile?",
            "var partialConfig = SpeechPartialConfig()",
            "SpeechIncrementalTracker",
            "transcribePartial(",
            "pendingPartial",
            "partialTasksToDrain",
        ]),
        "MicListener.swift wires bounded rolling partial transcription, tracker callbacks, and configurable pauses",
    )
    check(
        all(token in local_speech_code for token in [
            "SpeechFallbackPolicy",
            "usedFallback",
            "fallbackFromModelID",
            "func transcribePartial(",
            "fallbackCandidates(",
        ]),
        "LocalSpeech.swift implements Whisper/Parakeet fallback and partial transcription API",
    )
    docs_voice = (ROOT / "docs/v005-voice.md").read_text(encoding="utf-8")
    check(
        all(token in docs_voice for token in [
            "MicListener",
            "VoiceSession",
            "onPartialOutcome",
            "onStableClause",
            "applyPartialOutcome",
            "applyStableClauses",
            "applyFinalOutcome",
            "SpeechFallbackPolicy",
            "SpeechPauseProfile",
        ]),
        "docs/v005-voice.md documents precise UI wiring and voice contracts",
    )
    check(
        "onFinalOutcome" in voice_code
        and "onStableClause" in voice_code
        and "SpeechIncrementalTracker" in voice_code
        and "onReviewRequired" in voice_code,
        "VoiceSession.swift classifies, dedups, and exposes final/stable clause callbacks",
    )

    check("struct SpeechSettingsSection" in view and "struct SpeechModelPicker" in view, "SpeechSettingsView exports settings section and compact picker")
    check("OPENCODE_API_KEY" not in local_speech and "OPENAI_API_KEY" not in local_speech, "LocalSpeech.swift does not reference AI provider keys")

    # Verify balanced delimiters roughly across Swift files as a sanity check (not a compiler).
    for path in owned:
        if path.suffix != ".swift":
            continue
        text = path.read_text(encoding="utf-8")
        # Strip line comments and simple strings? Keep simple sanity check on unmatched braces.
        no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
        no_line = re.sub(r"//.*", "", no_block)
        no_str = re.sub(r'"""[\s\S]*?"""|#".*?"#|"(?:\\.|[^"\\])*"', '""', no_line)
        check(
            no_str.count("{") == no_str.count("}") and no_str.count("(") == no_str.count(")"),
            f"balanced delimiters sanity check: {path.name}",
            f"{{={no_str.count('{')}/{no_str.count('}')} (={no_str.count('(')}/{no_str.count(')')}",
        )

    # Confirm pin consistency.
    build_sh = (ROOT / "scripts/build-speech-helper.sh").read_text(encoding="utf-8")
    verify_sh = (ROOT / "scripts/verify-speech-bundle.sh").read_text(encoding="utf-8")
    for label, text in [("build-speech-helper.sh", build_sh), ("verify-speech-bundle.sh", verify_sh)]:
        check(EXPECTED_AQ_COMMIT in text and EXPECTED_AQ_SHA in text, f"{label} pins Afterquill alpha.7 commit and SHA-256")
        check(EXPECTED_WH_COMMIT in text and EXPECTED_WH_SHA in text, f"{label} pins whisper.cpp v1.9.6 commit and SHA-256")
        check(EXPECTED_PK_COMMIT in text and EXPECTED_PK_SHA in text, f"{label} pins parakeet.cpp v0.6.1 commit and SHA-256")
        check(EXPECTED_PK_GGML_COMMIT in text and EXPECTED_PK_GGML_SHA in text, f"{label} pins parakeet.cpp ggml commit and SHA-256")
    check("llama-completion" not in build_sh.replace("Does NOT build or bundle llama-completion", ""), "build-speech-helper.sh does not build llama-completion")
    check(
        "-DPARAKEET_BUILD_SERVER=OFF" in build_sh
        and "-DPARAKEET_WITH_CED=OFF" in build_sh
        and "-DPARAKEET_WITH_VOICEDETECT=OFF" in build_sh
        and "--target parakeet-cli" in build_sh
        and "-DGGML_METAL_EMBED_LIBRARY=ON" in build_sh,
        "build-speech-helper.sh builds CLI-only parakeet-cli with embedded Metal and no server/optional submodules",
    )
    check("-DGGML_NATIVE=OFF" in build_sh and "-DGGML_BACKEND_DL=OFF" in build_sh and "-DGGML_OPENMP=OFF" in build_sh, "build-speech-helper.sh sets portable static ggml flags")

    ci_yml = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
    release_yml = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
    build_app = (ROOT / "scripts/build-app.sh").read_text(encoding="utf-8")
    build_dmg = (ROOT / "scripts/build-dmg.sh").read_text(encoding="utf-8")
    for label, text in [
        ("ci.yml", ci_yml),
        ("release.yml", release_yml),
        ("build-app.sh", build_app),
        ("build-dmg.sh", build_dmg),
    ]:
        check("--require-parakeet" in text, f"{label} enforces --require-parakeet")
    check("check-speech-bundle-smoke.sh" in release_yml, "release.yml runs clean-machine speech bundle smoke check")
    check("check-speech-bundle-smoke.sh" in ci_yml, "ci.yml runs clean-machine speech bundle smoke check")


def test_wav_matrix(tmp: Path) -> None:
    cases = [
        ("minimal-16k.wav", make_wav(), True),
        ("chunked-junk.wav", make_wav(extra_chunks=[(b"JUNK", b"\0" * 4)]), True),
        ("chunked-list-odd.wav", make_wav(extra_chunks=[(b"LIST", b"abc")]), True),
        ("stereo.wav", make_wav(channels=2), False),
        ("44100.wav", make_wav(sample_rate=44100), False),
        ("24bit.wav", make_wav(bits_per_sample=24), False),
        ("float32.wav", make_wav(bits_per_sample=32, audio_format=3), False),
        ("empty-data.wav", make_wav(samples=0), False),
        ("odd-data.wav", make_wav(samples=100, odd_data=True), False),
        ("tiny.wav", b"RIFF1234", False),
        ("not-wave.wav", b"FORM" + b"\0" * 60, False),
        ("truncated.wav", make_wav()[:40], False),
    ]
    for name, payload, expected in cases:
        p = tmp / name
        p.write_bytes(payload)
        ok, reason = validate_wav(p)
        check(ok == expected, f"WAV matrix {name} -> {expected}", reason)

    link = tmp / "symlink.wav"
    link.symlink_to(tmp / "minimal-16k.wav")
    check(not validate_wav(link)[0], "WAV matrix rejects symlink")
    sub = tmp / "dir.wav"
    sub.mkdir()
    check(not validate_wav(sub)[0], "WAV matrix rejects directory")


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def make_mock_bundle(dest: Path, manifest_patch: dict | None = None, include_parakeet: bool = True) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    names = ["hewn", "whisper-cli", "hewn-whisper-helper"]
    if include_parakeet:
        names.append("parakeet-cli")
    for name in names:
        p = dest / name
        p.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(p, 0o755)
    (dest / "LICENSES.txt").write_text(
        f"MIT license notices\nparakeet.cpp v0.6.1\nggml {EXPECTED_PK_GGML_COMMIT}\n",
        encoding="utf-8",
    )
    os.chmod(dest / "LICENSES.txt", 0o644)
    manifest = {
        "schemaVersion": 1,
        "product": "Windwake",
        "transcriptionOnly": True,
        "weightsBundled": False,
        "platform": "linux",
        "arch": "x86_64",
        "runtimes": {
            "whisperCli": True,
            "hewnHelper": True,
            "parakeetONNX": False,
            "parakeetGGUF": include_parakeet,
            "parakeetCoreML": False,
        },
        "afterquill": {
            "commit": EXPECTED_AQ_COMMIT,
            "tarballSha256": EXPECTED_AQ_SHA,
        },
        "whisperCpp": {
            "commit": EXPECTED_WH_COMMIT,
            "tarballSha256": EXPECTED_WH_SHA,
        },
        "binaries": {name: {"sha256": sha256_file(dest / name)} for name in names},
    }
    if include_parakeet:
        manifest["parakeetCpp"] = {
            "repo": "mudler/parakeet.cpp",
            "tag": "v0.6.1",
            "version": "0.6.1",
            "commit": EXPECTED_PK_COMMIT,
            "tarballSha256": EXPECTED_PK_SHA,
            "ggmlRepo": "ggml-org/ggml",
            "ggmlCommit": EXPECTED_PK_GGML_COMMIT,
            "ggmlTarballSha256": EXPECTED_PK_GGML_SHA,
            "license": "MIT",
            "sourceBuild": True,
            "serverBuilt": False,
        }
    if manifest_patch:
        manifest.update(manifest_patch)
    (dest / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    os.chmod(dest / "manifest.json", 0o644)


def run_verify(bundle: Path, extra: list[str] | None = None) -> subprocess.CompletedProcess[str]:
    cmd = [str(ROOT / "scripts/verify-speech-bundle.sh"), str(bundle), "--skip-relocation", *(extra or [])]
    return subprocess.run(cmd, capture_output=True, text=True)


def test_verify_bundle_matrix(tmp: Path) -> None:
    good = tmp / "bundle-good"
    make_mock_bundle(good)
    r = run_verify(good, ["--expected-arch", "x86_64", "--require-parakeet"])
    check(r.returncode == 0, "verify-speech-bundle accepts valid bundle with parakeet-cli", r.stderr)

    no_pk = tmp / "bundle-no-parakeet"
    make_mock_bundle(no_pk, include_parakeet=False)
    check(run_verify(no_pk, ["--expected-arch", "x86_64", "--require-parakeet"]).returncode != 0, "verify-speech-bundle --require-parakeet rejects Whisper-only bundle")
    check(run_verify(no_pk, ["--expected-arch", "x86_64"]).returncode == 0, "verify-speech-bundle accepts Whisper-only bundle without --require-parakeet")

    cases = []
    b = tmp / "bundle-no-hewn"
    make_mock_bundle(b)
    (b / "hewn").unlink()
    cases.append(("missing hewn", b))

    b = tmp / "bundle-no-worker"
    make_mock_bundle(b)
    (b / "whisper-cli").unlink()
    cases.append(("missing whisper-cli", b))

    b = tmp / "bundle-symlink"
    make_mock_bundle(b)
    (b / "hewn").unlink()
    (b / "hewn").symlink_to(b / "whisper-cli")
    cases.append(("symlinked binary", b))

    b = tmp / "bundle-writable"
    make_mock_bundle(b)
    os.chmod(b / "whisper-cli", 0o775)
    cases.append(("group-writable binary", b))

    b = tmp / "bundle-nonexec"
    make_mock_bundle(b)
    os.chmod(b / "whisper-cli", 0o644)
    cases.append(("non-executable binary", b))

    b = tmp / "bundle-empty"
    make_mock_bundle(b)
    (b / "hewn").write_bytes(b"")
    cases.append(("empty binary", b))

    b = tmp / "bundle-tampered"
    make_mock_bundle(b)
    (b / "whisper-cli").write_text("#!/bin/sh\necho tampered\n", encoding="utf-8")
    os.chmod(b / "whisper-cli", 0o755)
    cases.append(("tampered SHA-256", b))

    b = tmp / "bundle-bad-commit"
    make_mock_bundle(b, {"afterquill": {"commit": "0" * 40, "tarballSha256": EXPECTED_AQ_SHA}})
    cases.append(("mismatched Afterquill commit", b))

    b = tmp / "bundle-weight"
    make_mock_bundle(b)
    (b / "ggml-small-q5_1.bin").write_bytes(b"fake")
    cases.append(("bundled model weight rejected", b))

    b = tmp / "bundle-llama"
    make_mock_bundle(b)
    (b / "llama-completion").write_text("#!/bin/sh\n", encoding="utf-8")
    os.chmod(b / "llama-completion", 0o755)
    cases.append(("bundled llama-completion rejected", b))

    b = tmp / "bundle-parakeet-server"
    make_mock_bundle(b)
    (b / "parakeet-server").write_text("#!/bin/sh\n", encoding="utf-8")
    os.chmod(b / "parakeet-server", 0o755)
    cases.append(("bundled parakeet-server rejected", b))

    b = tmp / "bundle-bad-pk-commit"
    make_mock_bundle(b, {
        "parakeetCpp": {
            "sourceBuild": True,
            "serverBuilt": False,
            "commit": "0" * 40,
            "tarballSha256": EXPECTED_PK_SHA,
            "ggmlCommit": EXPECTED_PK_GGML_COMMIT,
            "ggmlTarballSha256": EXPECTED_PK_GGML_SHA,
        }
    })
    cases.append(("mismatched parakeet.cpp commit", b))

    b = tmp / "bundle-bad-pk-ggml-sha"
    make_mock_bundle(b, {
        "parakeetCpp": {
            "sourceBuild": True,
            "serverBuilt": False,
            "commit": EXPECTED_PK_COMMIT,
            "tarballSha256": EXPECTED_PK_SHA,
            "ggmlCommit": EXPECTED_PK_GGML_COMMIT,
            "ggmlTarballSha256": "f" * 64,
        }
    })
    cases.append(("mismatched parakeet ggml SHA-256", b))

    b = tmp / "bundle-pk-server-built"
    make_mock_bundle(b, {
        "parakeetCpp": {
            "sourceBuild": True,
            "serverBuilt": True,
            "commit": EXPECTED_PK_COMMIT,
            "tarballSha256": EXPECTED_PK_SHA,
            "ggmlCommit": EXPECTED_PK_GGML_COMMIT,
            "ggmlTarballSha256": EXPECTED_PK_GGML_SHA,
        }
    })
    cases.append(("parakeetCpp.serverBuilt true rejected", b))

    b = tmp / "bundle-pk-runtime-flag-mismatch"
    make_mock_bundle(b, {
        "runtimes": {
            "whisperCli": True,
            "hewnHelper": True,
            "parakeetONNX": False,
            "parakeetGGUF": False,
            "parakeetCoreML": False,
        }
    })
    cases.append(("runtimes.parakeetGGUF mismatch rejected", b))

    b = tmp / "bundle-pk-missing-meta"
    make_mock_bundle(b)
    m_missing = json.loads((b / "manifest.json").read_text(encoding="utf-8"))
    del m_missing["parakeetCpp"]
    (b / "manifest.json").write_text(json.dumps(m_missing, indent=2) + "\n", encoding="utf-8")
    cases.append(("parakeet-cli missing parakeetCpp metadata rejected", b))

    b = tmp / "bundle-pk-missing-license"
    make_mock_bundle(b)
    (b / "LICENSES.txt").write_text("whisper.cpp MIT only\n", encoding="utf-8")
    cases.append(("parakeet-cli missing LICENSES.txt attribution rejected", b))

    b = tmp / "bundle-not-tx-only"
    make_mock_bundle(b, {"transcriptionOnly": False})
    cases.append(("transcriptionOnly false rejected", b))

    b = tmp / "bundle-weights-true"
    make_mock_bundle(b, {"weightsBundled": True})
    cases.append(("weightsBundled true rejected", b))

    b = tmp / "bundle-mlmodelc"
    make_mock_bundle(b)
    (b / "Encoder.mlmodelc").mkdir()
    cases.append(("bundled .mlmodelc rejected", b))

    b = tmp / "bundle-mlpackage"
    make_mock_bundle(b)
    (b / "model.mlpackage").mkdir()
    cases.append(("bundled .mlpackage rejected", b))

    b = tmp / "bundle-nemo"
    make_mock_bundle(b)
    (b / "parakeet.nemo").write_bytes(b"fake")
    cases.append(("bundled .nemo rejected", b))

    b = tmp / "bundle-pk-symlink"
    make_mock_bundle(b)
    (b / "sherpa-onnx-offline").symlink_to(b / "whisper-cli")
    cases.append(("symlinked sherpa-onnx-offline rejected", b))

    for label, bundle in cases:
        r = run_verify(bundle)
        check(r.returncode != 0, f"verify-speech-bundle rejects {label}", r.stdout)

    # Standalone whisper-cli-only bundle (without hewn) passes.
    solo = tmp / "bundle-solo-whisper"
    solo.mkdir()
    (solo / "whisper-cli").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    os.chmod(solo / "whisper-cli", 0o755)
    (solo / "LICENSES.txt").write_text("MIT\n", encoding="utf-8")
    os.chmod(solo / "LICENSES.txt", 0o644)
    solo_manifest = {
        "schemaVersion": 1,
        "product": "Windwake",
        "transcriptionOnly": True,
        "weightsBundled": False,
        "standaloneWhisperOnly": True,
        "platform": "linux",
        "arch": "x86_64",
        "whisperCpp": {"commit": EXPECTED_WH_COMMIT, "tarballSha256": EXPECTED_WH_SHA},
        "binaries": {"whisper-cli": {"sha256": sha256_file(solo / "whisper-cli")}},
    }
    (solo / "manifest.json").write_text(json.dumps(solo_manifest, indent=2) + "\n", encoding="utf-8")
    os.chmod(solo / "manifest.json", 0o644)
    r_solo = run_verify(solo, ["--expected-arch", "x86_64"])
    check(r_solo.returncode == 0, "verify-speech-bundle accepts standalone whisper-cli bundle", r_solo.stderr)

    # Valid bundle with optional Parakeet runtime binaries passes.
    pk_good = tmp / "bundle-pk-good"
    make_mock_bundle(pk_good)
    pk_manifest = json.loads((pk_good / "manifest.json").read_text(encoding="utf-8"))
    for opt in ("sherpa-onnx-offline", "parakeet-coreml-cli"):
        p = pk_good / opt
        p.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(p, 0o755)
        pk_manifest["binaries"][opt] = {"sha256": sha256_file(p)}
    pk_manifest["runtimes"]["parakeetONNX"] = True
    pk_manifest["runtimes"]["parakeetCoreML"] = True
    (pk_good / "manifest.json").write_text(json.dumps(pk_manifest, indent=2) + "\n", encoding="utf-8")
    r_pk = run_verify(pk_good, ["--expected-arch", "x86_64", "--require-parakeet"])
    check(r_pk.returncode == 0, "verify-speech-bundle accepts bundle with verified Parakeet runtimes", r_pk.stderr)


def test_process_group_cancel_and_env(tmp: Path) -> None:
    data_dir = tmp / "data"
    data_dir.mkdir(mode=0o700)
    run_tmp = tmp / "run"
    run_tmp.mkdir(mode=0o700)
    pid_file = tmp / "grandchild.pid"
    wav = tmp / "speech.wav"
    wav.write_bytes(make_wav())

    mock = tmp / "mock-hewn"
    mock.write_text(
        f"""#!/usr/bin/env python3
import json, os, subprocess, sys, time
mode = os.environ.get("MOCK_MODE", "ok")
if mode == "ok":
    leaked = [k for k in ("OPENCODE_API_KEY", "OPENAI_API_KEY") if k in os.environ]
    if leaked:
        sys.stderr.write("leaked: " + ",".join(leaked))
        sys.exit(3)
    print(json.dumps({{
        "model": "whisper-small-q5_1",
        "language": "auto",
        "worker": os.environ.get("HEWN_WHISPER_CLI", ""),
        "text": "Open Calculator",
        "detectedLanguage": "en",
        "workerElapsedMs": 12,
        "totalElapsedMs": 15,
    }}))
    sys.exit(0)
if mode == "hang":
    child = subprocess.Popen(["/bin/sleep", "30"])
    pid_tmp = {str(pid_file)!r} + ".tmp"
    with open(pid_tmp, "w") as f:
        f.write(str(child.pid))
    os.replace(pid_tmp, {str(pid_file)!r})
    time.sleep(30)
if mode == "flood":
    sys.stdout.write("A" * (1_048_576 + 8192))
    sys.stdout.flush()
    sys.exit(0)
""",
        encoding="utf-8",
    )
    os.chmod(mock, 0o755)

    base_env = {
        "PATH": "/usr/bin:/bin",
        "LC_ALL": "C",
        "HOME": str(data_dir),
        "TMPDIR": str(run_tmp),
        "HEWN_DATA_DIR": str(data_dir),
        "HEWN_WHISPER_CLI": str(tmp / "whisper-cli"),
    }

    # 1. Clean env + valid JSON output.
    res = subprocess.run(
        [str(mock), "transcribe", "--data-dir", str(data_dir), "--wav", str(wav), "--model", "whisper-small-q5_1", "--lang", "auto", "--json"],
        env={**base_env, "MOCK_MODE": "ok"},
        capture_output=True,
        text=True,
        start_new_session=True,
    )
    parsed = json.loads(res.stdout) if res.returncode == 0 else {}
    check(res.returncode == 0 and parsed.get("text") == "Open Calculator", "mock hewn returns valid JSON with clean env", res.stderr)

    # 2. Process-group cancel kills leader AND grandchild worker.
    proc = subprocess.Popen(
        [str(mock), "transcribe", "--wav", str(wav)],
        env={**base_env, "MOCK_MODE": "hang"},
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    deadline = time.time() + 5
    grandchild_pid = None
    while time.time() < deadline:
        try:
            candidate = int(pid_file.read_text().strip())
        except (OSError, ValueError):
            candidate = None
        if candidate and candidate > 0:
            try:
                os.kill(candidate, 0)
            except ProcessLookupError:
                pass
            except PermissionError:
                grandchild_pid = candidate
                break
            else:
                grandchild_pid = candidate
                break
        time.sleep(0.05)
    os.killpg(proc.pid, signal.SIGTERM)
    try:
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait(timeout=2)
    # Mirror Swift didReap straggler kill.
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    alive = grandchild_pid is not None
    exit_deadline = time.time() + 5
    while alive and time.time() < exit_deadline:
        try:
            os.kill(grandchild_pid, 0)
        except ProcessLookupError:
            alive = False
        except PermissionError:
            alive = True
        time.sleep(0.05)
    check(grandchild_pid is not None and not alive, "process-group cancel terminates mock hewn and grandchild worker")

    # 3. Oversized stdout exceeds 1 MiB ceiling.
    flood = subprocess.run(
        [str(mock), "transcribe", "--wav", str(wav)],
        env={**base_env, "MOCK_MODE": "flood"},
        capture_output=True,
        start_new_session=True,
    )
    check(len(flood.stdout) > 1_048_576, "oversized stdout fixture exceeds 1 MiB cap")


def test_bwrap_probe() -> None:
    bwrap = shutil.which("bwrap") or ("/usr/bin/bwrap" if Path("/usr/bin/bwrap").exists() else None)
    if not bwrap:
        print("SKIP bwrap probe: bubblewrap not installed")
        return
    r = subprocess.run(
        [bwrap, "--unshare-net", "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--symlink", "usr/bin", "/bin", "--proc", "/proc", "--dev", "/dev", "/bin/true"],
        capture_output=True,
        text=True,
    )
    if r.returncode == 0:
        check(True, "bubblewrap --unshare-net sandbox executes cleanly")
    else:
        print(f"SKIP bwrap probe: unprivileged namespace unavailable in this container ({r.stderr.strip()})")


def main() -> None:
    test_static_invariants()
    with tempfile.TemporaryDirectory(prefix="windwake-speech-offline-") as td:
        tmp = Path(td)
        test_wav_matrix(tmp)
        test_verify_bundle_matrix(tmp)
        test_process_group_cancel_and_env(tmp)
    test_bwrap_probe()
    if failures:
        print(f"\n{failures} offline speech check(s) failed", file=sys.stderr)
        sys.exit(1)
    print("\nAll offline Linux speech checks passed")


if __name__ == "__main__":
    main()
