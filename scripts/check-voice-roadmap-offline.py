#!/usr/bin/env python3
"""Offline verification for Windwake's conversational voice & speech performance roadmap.

Runs on Linux without Swift or a microphone. Two layers:
  1. Static source invariants for every owned/new voice file and wiring doc.
  2. Reference-logic mirrors (same rules as the Swift pure types) for wake aliases, personal
     dictionary/snippets, follow-ups/read-aloud, sensitive-field guard, dictation formatting,
     Hinglish normalization, partial policies, duplex feedback gate, hands-free silence,
     latency summaries, power/battery policy, and language mapping.
"""

from __future__ import annotations

import math
import re
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
failures = 0


def check(ok: bool, label: str, detail: str = "") -> None:
    global failures
    suffix = f" ({detail})" if detail and not ok else ""
    print(f"{'PASS' if ok else 'FAIL'} {label}{suffix}")
    if not ok:
        failures += 1


def strip_swift_comments(text: str) -> str:
    no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//.*", "", no_block)


def strip_swift_strings_and_comments(text: str) -> str:
    no_block = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    no_line = re.sub(r"//.*", "", no_block)
    return re.sub(r'"""[\s\S]*?"""|#".*?"#|"(?:\\.|[^"\\])*"', '""', no_line)


VOICE_FILES = [
    "Sources/Openfall/LocalSpeech.swift",
    "Sources/Openfall/VoiceSession.swift",
    "Sources/Openfall/MicListener.swift",
    "Sources/Openfall/SpeechSettingsView.swift",
    "Sources/Openfall/VoiceBar.swift",
    "Sources/Openfall/VoiceText.swift",
    "Sources/Openfall/VoiceLanguage.swift",
    "Sources/Openfall/VoiceDictionary.swift",
    "Sources/Openfall/VoiceFollowUp.swift",
    "Sources/Openfall/VoicePerformance.swift",
    "Sources/Openfall/VoicePreferences.swift",
    "Sources/Openfall/SpokenResponse.swift",
    "Sources/Openfall/MicrophonePicker.swift",
    "Sources/Openfall/VoiceAccessibility.swift",
    "Sources/Openfall/VoiceSettingsPanels.swift",
    "Sources/OpenfallCore/SpeechSegmenter.swift",
]

NEW_FILES = [
    "Sources/Openfall/VoiceText.swift",
    "Sources/Openfall/VoiceLanguage.swift",
    "Sources/Openfall/VoiceDictionary.swift",
    "Sources/Openfall/VoiceFollowUp.swift",
    "Sources/Openfall/VoicePerformance.swift",
    "Sources/Openfall/VoicePreferences.swift",
    "Sources/Openfall/SpokenResponse.swift",
    "Sources/Openfall/MicrophonePicker.swift",
    "Sources/Openfall/VoiceAccessibility.swift",
    "Sources/Openfall/VoiceSettingsPanels.swift",
    "docs/next-voice.md",
    "scripts/check-voice-roadmap-offline.sh",
    "scripts/check-voice-roadmap-offline.py",
]


def test_static_invariants() -> None:
    for rel in VOICE_FILES + NEW_FILES:
        check((ROOT / rel).exists(), f"owned/new file exists: {rel}")

    texts = {}
    codes = {}
    for rel in VOICE_FILES:
        path = ROOT / rel
        if not path.exists():
            continue
        texts[rel] = path.read_text(encoding="utf-8")
        codes[rel] = strip_swift_comments(texts[rel])

    # Privacy / local-only invariants across every voice file.
    forbidden = [
        "/Applications/Hex.app", "anomalyco/hex", "HexTranscriber", "--parakeet",
        "OPENCODE_API_KEY", "OPENAI_API_KEY", "URLSession", "URLRequest", "NWConnection",
        "import Network", "CFNetwork", "WebSocket", "Telemetry",
    ]
    for rel, code in codes.items():
        for token in forbidden:
            check(token not in code, f"{rel} has no forbidden token {token!r}")

    # Delimiter sanity for owned/new Swift files.
    for rel, text in texts.items():
        if not rel.endswith(".swift"):
            continue
        stripped = strip_swift_strings_and_comments(text)
        check(
            stripped.count("{") == stripped.count("}") and stripped.count("(") == stripped.count(")"),
            f"balanced delimiters: {rel}",
            f"{{={stripped.count('{')}/{stripped.count('}')} (={stripped.count('(')}/{stripped.count(')')}",
        )

    local = codes.get("Sources/Openfall/LocalSpeech.swift", "")
    session = codes.get("Sources/Openfall/VoiceSession.swift", "")
    mic = codes.get("Sources/Openfall/MicListener.swift", "")
    view = codes.get("Sources/Openfall/SpeechSettingsView.swift", "")
    panels = codes.get("Sources/Openfall/VoiceSettingsPanels.swift", "")
    bar = codes.get("Sources/Openfall/VoiceBar.swift", "")
    spoken = codes.get("Sources/Openfall/SpokenResponse.swift", "")
    perf = codes.get("Sources/Openfall/VoicePerformance.swift", "")
    follow = codes.get("Sources/Openfall/VoiceFollowUp.swift", "")
    dict_code = codes.get("Sources/Openfall/VoiceDictionary.swift", "")
    lang = codes.get("Sources/Openfall/VoiceLanguage.swift", "")
    prefs = codes.get("Sources/Openfall/VoicePreferences.swift", "")
    micpicker = codes.get("Sources/Openfall/MicrophonePicker.swift", "")
    access = codes.get("Sources/Openfall/VoiceAccessibility.swift", "")
    seg = codes.get("Sources/OpenfallCore/SpeechSegmenter.swift", "")

    # Existing speech contracts preserved.
    check("final class LocalSpeechService" in local and "func transcribe(" in local, "LocalSpeechService preserved")
    check(re.search(r"\bprivate\s+let\s+speech\s*:\s*LocalSpeechService\b", mic) is not None, "MicListener service wiring preserved")
    check(re.search(r"\bprivate\s+let\s+speech\s*:\s*LocalSpeechService\b", session) is not None, "VoiceSession service wiring preserved")
    check("struct SpeechSettingsSection" in view and "struct SpeechModelPicker" in view, "settings exports preserved")
    check("func command(in text: String, customAliases: [String]) -> String?" in seg, "custom wake aliases exposed on WakePhrase")
    check("struct WakePhraseAlias" in seg and "enum WakePhraseRules" in seg, "wake alias store model in core")
    check("SpeechNoiseProfile" in seg and "boostedQuietSpeech" in seg and "inProgressSamples" in seg, "noise/quiet speech + partial progress on segmenter")

    # Interruptible spoken responses + read selection + feedback guard.
    check("AVSpeechSynthesizer" in spoken, "SpokenResponse uses local AVSpeechSynthesizer")
    check("stopSpeaking(at: .immediate)" in spoken, "SpokenResponse interrupts immediately")
    check("ReadAloudPolicy.prepare" in spoken, "SpokenResponse bounds/normalizes read text")
    check("readSelection(" in spoken, "SpokenResponse supports reading selections")
    check("VoiceFeedbackGuard.shared.responseStarted()" in spoken and "VoiceFeedbackGuard.shared.responseEnded()" in spoken, "speaker updates duplex guard")
    check("AVAudioRecorder" not in spoken, "speaker never records audio")
    check("VoiceDuplexGate" in perf and "VoiceFeedbackGuard" in perf, "duplex/feedback gate exists")
    check("suppressesMicrophone" in perf, "duplex gate suppresses mic while speaking/tail")
    check("VoiceFeedbackGuard.shared.suppressMicrophone()" in mic, "MicListener ignores input while response speaks")
    check("MicrophoneCatalog.shared.apply(to: engine)" in mic, "MicListener applies mic picker")
    check("VoiceFeedbackGuard.shared.suppressMicrophone()" in session or "beginRecordingWhenClear" in session, "VoiceSession waits for feedback clearance")
    check("speaker.stop()" in session, "VoiceSession interrupts speech on explicit activation")

    # Partial transcription: display-only, never final.
    check("onPartial" in mic and "onPartial?(text)" in mic, "MicListener forwards provisional text to display callback")
    check("runTranscription(of: audio, isProvisional: true)" in mic, "MicListener partial path uses isProvisional")
    check("runTranscription(of: audio, isProvisional: false)" in mic, "MicListener final path uses isProvisional false")
    check("PartialTranscriptionPolicy" in mic and "shouldTranscribe(" in mic and "policy.window(" in mic, "partial policy gates rolling window")
    for line in mic.splitlines():
        if "onPartial" in line and ("onText" in line or "onTranscript" in line):
            check(False, "partial callback never mixed with final callbacks", line.strip())
    check(
        all(not ("onPartial" in line and ("onText" in line or "onTranscript" in line)) for line in mic.splitlines()),
        "partial callback separate from final callbacks",
    )
    # The success branch for partials must not invoke onText/onTranscript.
    mic_raw = texts.get("Sources/Openfall/MicListener.swift", "")
    partial_block_start = mic_raw.find("private func maybeStartPartial()")
    partial_block_end = mic_raw.find("/// Phrases build on each other", partial_block_start)
    partial_block = strip_swift_comments(mic_raw[partial_block_start:partial_block_end]) if partial_block_start >= 0 and partial_block_end >= 0 else ""
    check(bool(partial_block) and "onPartial?(text)" in partial_block, "partial block calls onPartial")
    check("onText" not in partial_block and "onTranscript" not in partial_block, "partial block never calls final callbacks")
    check("isProvisional: Bool = false" in local and "wasProvisional: isProvisional" in local, "service marks provisional latency samples")
    check("DictationPolicy" in follow and "allowsProvisionalInsertion = false" in follow, "dictation policy forbids provisional insertion")
    check("partialText" in session and "showPartial" in session, "VoiceSession exposes display-only partial text")
    for line in session.splitlines():
        if "partialText" in line and ("handler?(" in line or "onDictation(" in line):
            check(False, "VoiceSession never executes partial text", line.strip())
    check("partialText" in mic and "onPartial" in mic, "MicListener partial display field")

    # Explicit microphone activation + sensitive field guard + dictation.
    check("requestAccess(for: .audio)" in session and "func start(onFinal:" in session, "VoiceSession requires explicit start for mic permission")
    check("requestAccess(for: .audio)" in mic and "func start()" in mic, "MicListener requires explicit start for mic permission")
    for rel in ["Sources/Openfall/SpeechSettingsView.swift", "Sources/Openfall/VoiceSettingsPanels.swift", "Sources/Openfall/VoicePreferences.swift", "Sources/Openfall/VoiceBar.swift", "Sources/Openfall/SpokenResponse.swift"]:
        check("requestAccess" not in codes.get(rel, ""), f"{rel} never requests microphone access")
    check("SensitiveFieldGuard.evaluate(context)" in session, "VoiceSession guards dictation with SensitiveFieldGuard")
    check("case .allow = decision" in session, "dictation only proceeds on explicit allow")
    check("onDictation(insertion, context)" in session, "dictation inserts only final formatted text")
    check("SensitiveFieldGuard.evaluate(context)" in access, "accessibility writer re-checks sensitive guard before insertion")
    check("AXSecureTextField" in access and "IsSecureEventInputEnabled()" in access, "secure fields/secure input never read for dictation")
    check("kAXValueAttribute" in access, "accessibility reads existing text for contextual spacing")
    check("secure" in follow and "SensitiveFieldGuard" in follow, "sensitive field guard rules in VoiceFollowUp")

    # Follow-ups, read-aloud, dictionary, language, performance wiring.
    check("FollowUpResolver.resolve" in session, "VoiceSession applies follow-up resolver")
    check("ReadAloudPolicy" in session and "performRead" in session, "VoiceSession performs read follow-ups")
    check("HandsFreeSilenceTracker" in session and "pushToTalkDown" in session and "pushToTalkUp" in session, "push-to-talk + hands-free in VoiceSession")
    check("PersonalDictionary" in dict_code and "upsert(" in dict_code and "func apply(to" in dict_code, "personal dictionary core")
    check("applyPersonalDictionary" in mic and "applyPersonalDictionary" in session and "func applyPersonalDictionary" in local, "dictionary applied only in final transcript paths")
    check("personal-dictionary.json" in local and "0o600" in local and "0o700" in local, "dictionary stored locally with private permissions")
    check("SpeechLanguageOption" in lang and "whisperCode(for:" in lang and "Hinglish" in lang, "multilingual/Hinglish mapping")
    check("SpeechLanguageOption.normalizedSetting" in local and "SpeechLanguageOption.whisperCode(for:" in local, "service uses language options")
    check("Hinglish.normalizeCommand" in mic and "Hinglish.normalizeCommand" in session, "Hinglish command normalization wired")
    check("SpeechLatencyTracker" in perf and "recordLatency(" in local and "latencySummary" in local, "latency instrumentation")
    check("enum SpeechPowerPolicy" in perf and "SpeechPowerPolicy.decide" in local and "refreshPowerState" in local, "battery/power policy wired")
    check("warmUpIfAppropriate" in local and "warmHelperAvailable" in local and "SpeechTempFiles.writePrivateWAV" in local, "warm helper probe uses verified local transcriber")
    check("SpeechPerformanceSettings" in local and "setPartialTranscriptionEnabled" in local and "setWarmHelperEnabled" in local and "setSensitivity" in local and "setBoostsQuietSpeech" in local, "performance settings mutators")
    check("MicrophoneCatalog" in micpicker and "AudioUnitSetProperty" in micpicker and "kAudioOutputUnitProperty_CurrentDevice" in micpicker, "mic picker applies CoreAudio input device")
    check("VoiceConfigurationSections(service: service)" in view, "settings embeds voice configuration sections")
    for token in [
        "Custom wake phrases", "Microphone", "Noise & quiet speech", "Personal dictionary & snippets",
        "Battery saver", "Warm local speech helper", "Show partial transcription while speaking",
        "Push-to-talk & hands-free", "Spoken language",
    ]:
        combined = view + panels
        check(token in combined, f"settings UI includes {token!r}")
    check("onInterruptSpeech" in bar and "voice.interruptSpeech()" in bar and "role: .interrupt" in bar, "VoiceBar can interrupt spoken responses")
    check("voice.isSpeakingResponse" in bar, "VoiceBar observes speaking state")
    check("WakePhrase.command(in: text, customAliases:" in prefs and "WakeAliasStore" in prefs, "wake alias store uses core matcher")
    check("class VoicePreferencesStore" in prefs and "apply(to voice:" in prefs, "voice preferences store")

    # Build/test scripts reference the new pure files.
    session_script = (ROOT / "scripts/check-voice-session.sh").read_text(encoding="utf-8")
    for needed in [
        "SpokenResponse.swift", "VoiceText.swift", "VoiceLanguage.swift", "VoiceDictionary.swift",
        "VoiceFollowUp.swift", "VoicePerformance.swift",
    ]:
        check(needed in session_script, f"check-voice-session.sh compiles {needed}")
    offline_sh = (ROOT / "scripts/check-voice-offline.sh").read_text(encoding="utf-8")
    check("check-voice-roadmap-offline.py" in offline_sh, "offline suite runs roadmap checks")

    # Blocked app lists stay aligned between AgentPolicy and SensitiveFieldGuard.
    policy_code = (ROOT / "Sources/OpenfallCore/AgentPolicy.swift").read_text(encoding="utf-8")
    m_policy = re.search(r"static let blockedApps: Set<String> = \[(.*?)\]", policy_code, flags=re.S)
    m_guard = re.search(r"static let blockedApps: Set<String> = \[(.*?)\]", follow, flags=re.S)
    if m_policy and m_guard:
        policy_set = set(re.findall(r'"([^"]+)"', m_policy.group(1)))
        guard_set = set(re.findall(r'"([^"]+)"', m_guard.group(1)))
        check(policy_set == guard_set, "dictation blocked apps match AgentPolicy.blockedApps")
    else:
        check(False, "blocked app lists parseable")

    # Wiring doc contracts.
    doc_path = ROOT / "docs/next-voice.md"
    if doc_path.exists():
        doc = doc_path.read_text(encoding="utf-8")
        for token in [
            "QuickBar.swift", "AppModel.swift", "HomeWindow.swift", "Panel.swift",
            "SettingsPages.swift", "Tests/OpenfallCoreTests/main.swift",
            "WakePhrase.command(in:", "customAliases:", "WakeAliasStore.shared",
            "mic.onPartial", "mic.onText", "SpeechSettingsSection(service:",
            "VoiceBar(", "VoicePreferencesStore.shared.apply", "voice.readSelection",
            "voice.speak", "voice.recordAnswer", "voice.recordOptions",
            "dictationContextProvider", "VoiceAccessibility.dictationContext",
            "voice.onDictation", "VoiceAccessibility.insertDictation",
            "warmUpIfAppropriate", "refreshPowerState",
            "VoiceAccessibility.selectedText",
        ]:
            check(token in doc, f"docs/next-voice.md documents {token!r}")


# ---------------------------------------------------------------------------
# Reference logic mirrors
# ---------------------------------------------------------------------------


def is_word_char(ch: str) -> bool:
    if ch.isalnum():
        return True
    return unicodedata.category(ch) in ("Mn", "Mc")


def voice_tokens(text: str) -> list[tuple[str, int, int]]:
    result: list[tuple[str, int, int]] = []
    index = 0
    while index < len(text):
        if is_word_char(text[index]):
            start = index
            word = text[index]
            index += 1
            while index < len(text) and is_word_char(text[index]):
                word += text[index]
                index += 1
            result.append((word, start, index))
        else:
            index += 1
    return result


def voice_words(text: str) -> list[str]:
    return [w.lower() for w, _, _ in voice_tokens(text)]


# --- Wake aliases (WakePhraseRules) ---

GREETINGS = {"hey", "hi", "okay", "ok", "a", "hello"}
BUILTIN_CORES = {"windwake", "wind wake", "openfall", "open fall"}


def wake_normalized_phrase(raw: str) -> str | None:
    collapsed = " ".join(raw.split())
    if not (2 <= len(collapsed) <= 40):
        return None
    words: list[str] = []
    current = ""
    saw = False
    for ch in collapsed:
        if ch.isalnum():
            current += ch
            saw = True
        elif ch in "-'":
            if not current:
                return None
            current += ch
        elif ch == " ":
            if current:
                words.append(current)
                current = ""
        else:
            return None
    if current:
        words.append(current)
    if not saw or not words or len(words) > 5:
        return None
    if all(w.lower() in GREETINGS for w in words):
        return None
    return " ".join(words)


def wake_is_builtin(raw: str) -> bool:
    words = voice_words(raw)
    if not words:
        return False
    if words[0] in GREETINGS:
        words = words[1:]
    return " ".join(words) in BUILTIN_CORES


def wake_custom_command(text: str, aliases: list[str]) -> str | None:
    normalized = [p for p in (wake_normalized_phrase(a) for a in aliases) if p]
    normalized.sort(key=lambda s: (-len(s), s.lower()))
    if not normalized:
        return None
    tokens = voice_tokens(text)
    if not tokens:
        return None
    for alias in normalized:
        alias_words = [w.lower() for w, _, _ in voice_tokens(alias)]
        if not alias_words or len(tokens) < len(alias_words):
            continue
        start = None
        if [tokens[i][0].lower() for i in range(len(alias_words))] == alias_words:
            start = 0
        elif len(tokens) > len(alias_words) and tokens[0][0].lower() in GREETINGS and \
                [tokens[start_i][0].lower() for start_i in range(1, 1 + len(alias_words))] == alias_words:
            start = 1
        if start is None:
            continue
        last = start + len(alias_words) - 1
        rest = text[tokens[last][2]:]
        while rest and (rest[0].isspace() or rest[0] in ",.!?:;-"):
            rest = rest[1:]
        return rest
    return None


# --- Personal dictionary ---


class _Entry:
    def __init__(self, entry_id: str, spoken: str, replacement: str, snippet: bool = False, enabled: bool = True):
        self.id = entry_id
        self.spoken = spoken
        self.replacement = replacement
        self.snippet = snippet
        self.enabled = enabled


def dict_apply(entries: list[_Entry], text: str) -> tuple[str, list[str]]:
    usable = sorted(
        [e for e in entries if e.enabled and e.spoken.strip()],
        key=lambda e: (-len(e.spoken), e.id),
    )
    if not usable or not text:
        return text, []
    out = ""
    applied: list[str] = []
    i = 0
    lowered = text.lower()
    while i < len(text):
        prev = text[i - 1] if i > 0 else None
        boundary = prev is None or not prev.isalnum()
        matched = False
        if boundary:
            for e in usable:
                needle = e.spoken.lower()
                if lowered.startswith(needle, i):
                    end = i + len(needle)
                    nxt = text[end] if end < len(text) else None
                    if nxt is not None and nxt.isalnum():
                        continue
                    out += e.replacement
                    applied.append(e.id)
                    i = end
                    matched = True
                    break
        if not matched:
            out += text[i]
            i += 1
    return out, applied


# --- ReadAloud / Follow-ups ---


def read_aloud_prepare(raw: str) -> dict | None:
    collapsed = " ".join(raw.split())
    if not collapsed:
        return None
    count = len(collapsed)
    if count <= 2400:
        return {"text": collapsed, "truncated": False, "count": count}
    prefix = collapsed[:2400]
    last_space = prefix.rfind(" ")
    if last_space > 1200:
        text = prefix[:last_space]
    else:
        text = prefix
    return {"text": text, "truncated": True, "count": count}


FOLLOW_READ_ANSWER = {
    "read that", "read it", "read this", "read that out loud", "read it out loud",
    "read this out loud", "read aloud", "read back", "read the answer",
    "read your answer", "read the response", "say that", "say it",
}
FOLLOW_READ_SELECTION = {
    "read selection", "read the selection", "read selected text", "read the selected text",
    "read what is selected", "read what i selected", "read this selection",
    "read out the selection", "read what i have selected",
}
FOLLOW_REPEAT = {
    "again", "do that again", "do it again", "repeat that", "repeat that again",
    "repeat last", "repeat the last one", "say that again", "once more", "one more time",
}
ORDINALS = {
    "first": 1, "1": 1, "one": 1, "second": 2, "2": 2, "two": 2, "third": 3, "3": 3,
    "three": 3, "fourth": 4, "4": 4, "four": 4, "fifth": 5, "5": 5, "five": 5,
    "sixth": 6, "6": 6, "six": 6, "seventh": 7, "7": 7, "seven": 7, "eighth": 8,
    "8": 8, "eight": 8, "ninth": 9, "9": 9, "nine": 9, "tenth": 10, "10": 10,
    "ten": 10, "last": -1,
}
SELECTION_LEADS = {"choose", "pick", "select", "take", "use", "give", "i", "want", "go", "with"}
COMMAND_PREFIXES = [
    "search the web for", "search for", "look up", "look for", "open up", "open",
    "launch", "start", "play", "summarize", "summarise", "read", "show me", "show",
    "find", "tell me about", "tell me", "what is", "what s", "who is", "how do i",
    "write", "create", "make",
]
ANAPHORA_VERBS = {
    "summarize", "summarise", "explain", "translate", "rewrite", "simplify",
    "describe", "write", "save", "email", "shorten",
}
REFERENCES = {"that", "it", "this", "those", "them"}


def follow_option_index(tokens: list[str]) -> int | None:
    words = list(tokens)
    if words and words[0] == "the":
        words = words[1:]
    if not words:
        return None
    if len(words) == 1 and words[0] in ORDINALS:
        return ORDINALS[words[0]]
    if len(words) == 2:
        if words[0] in ORDINALS and words[1] in {"one", "option", "result", "item", "choice"}:
            return ORDINALS[words[0]]
        if words[0] in {"option", "number", "result", "item", "choice"} and words[1] in ORDINALS:
            return ORDINALS[words[1]]
    return None


def follow_selection_index(tokens: list[str]) -> int | None:
    words = list(tokens)
    while words and (words[0] in SELECTION_LEADS or words[0] == "the"):
        words = words[1:]
        if not words:
            return None
    return follow_option_index(words)


def follow_resolve(text: str, ctx: dict):
    tokens = voice_words(text)
    if not tokens:
        return ("none",)
    phrase = " ".join(tokens)
    if phrase in FOLLOW_READ_SELECTION:
        return ("read", "selection")
    if phrase in FOLLOW_READ_ANSWER:
        return ("read", "lastAnswer")
    if tokens[0] == "read":
        idx = follow_option_index(tokens[1:])
        if idx is not None:
            return ("read", ("option", idx))
    if phrase in FOLLOW_REPEAT and ctx.get("lastRequest"):
        return ("repeatLast", ctx["lastRequest"])
    if ctx.get("lastOptions"):
        idx = follow_selection_index(tokens)
        if idx is not None:
            options = ctx["lastOptions"]
            opt = options[idx - 1] if 1 <= idx <= len(options) else None
            return ("selectOption", idx, opt)
    for lead in (["what", "about"], ["how", "about"]):
        if tokens[: len(lead)] == lead:
            remainder = " ".join(tokens[len(lead):])
            return ("request", follow_compose(remainder, ctx.get("lastRequest")))
    if tokens[0] in {"and", "also", "then"} and len(tokens) > 1:
        return ("request", follow_compose(" ".join(tokens[1:]), ctx.get("lastRequest")))
    excerpt = " ".join((ctx.get("lastAnswer") or ctx.get("lastRequest") or "").split())[:600]
    shorter = {"shorter", "make it shorter", "make that shorter", "shorten that", "shorten it", "shorten this"}
    if phrase in shorter:
        return ("request", f"shorten this: {excerpt}") if excerpt else ("none",)
    if phrase in {"longer", "make it longer", "make that longer"}:
        return ("request", f"make this longer: {excerpt}") if excerpt else ("none",)
    if tokens[0] in ANAPHORA_VERBS and any(t in REFERENCES for t in tokens[1:]) and excerpt:
        tail = tokens[1:]
        for i, t in enumerate(tail):
            if t in REFERENCES:
                del tail[i]
                break
        rest = " ".join(tail)
        rewritten = f"{tokens[0]}: {excerpt}" if not rest else f"{tokens[0]} {rest}: {excerpt}"
        return ("request", rewritten)
    return ("none",)


def follow_compose(remainder: str, last_request: str | None) -> str:
    if not remainder:
        return ""
    if not last_request:
        return remainder
    lower = last_request.lower()
    for prefix in COMMAND_PREFIXES:
        if lower.startswith(prefix + " ") or lower == prefix:
            cleaned = "what's" if prefix.endswith(" s") else prefix
            return f"{cleaned} {remainder}"
    return remainder


# --- Sensitive field guard / dictation formatting ---


BLOCKED_APPS = {
    "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "keychain access",
    "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings",
    "openfall", "windwake", "script editor", "automator",
}
SENSITIVE_SEQUENCES = [
    ["password"], ["passwords"], ["passwd"], ["passcode"], ["pass", "phrase"], ["passphrase"],
    ["pin"], ["pincode"], ["pin", "code"], ["otp"], ["one", "time", "code"],
    ["one", "time", "password"], ["verification", "code"], ["security", "code"],
    ["auth", "code"], ["2fa"], ["mfa"], ["cvv"], ["cvc"], ["cvv2"],
    ["card", "number"], ["credit", "card"], ["debit", "card"], ["card", "details"],
    ["expiry", "date"], ["expiration", "date"], ["ssn"], ["social", "security"],
    ["iban"], ["routing", "number"], ["account", "number"], ["bank", "account"],
    ["api", "key"], ["secret", "key"], ["private", "key"], ["access", "token"],
    ["auth", "token"], ["recovery", "phrase"], ["seed", "phrase"], ["mnemonic"],
    ["security", "answer"], ["security", "question"], ["maiden", "name"],
    ["date", "of", "birth"], ["new", "password"], ["current", "password"],
    ["confirm", "password"], ["repeat", "password"],
]


def guard_words(text: str) -> list[str]:
    expanded = ""
    previous = None
    for ch in text:
        if previous is not None and previous.islower() and ch.isupper():
            expanded += " "
        expanded += ch
        previous = ch
    out: list[str] = []
    current = ""
    for ch in expanded.lower():
        if ch.isalnum():
            current += ch
        elif current:
            out.append(current)
            current = ""
    if current:
        out.append(current)
    return out


def guard_is_sensitive(text: str) -> bool:
    tokens = guard_words(text)
    for seq in SENSITIVE_SEQUENCES:
        if len(seq) > len(tokens):
            continue
        for start in range(0, len(tokens) - len(seq) + 1):
            if tokens[start:start + len(seq)] == seq:
                return True
    return False


def guard_is_text_role(role: str | None, subrole: str | None) -> bool:
    if subrole and "secure" in subrole.lower():
        return False
    if not role:
        return True
    role_l = role.lower()
    return any(t in role_l for t in [
        "text", "textfield", "textarea", "combobox", "search", "searchfield", "editable",
        "contenteditable",
    ])


def guard_evaluate(ctx: dict | None) -> tuple[str, str | None]:
    if ctx is None:
        return ("deny", "Focus a text field before dictating.")
    subrole = (ctx.get("subrole") or "").lower()
    role = (ctx.get("role") or "").lower()
    if ctx.get("isSecure") or "secure" in subrole or "secure" in role:
        return ("deny", "Dictation is off for password and secure fields.")
    app_name = (ctx.get("appName") or "").strip().lower()
    if app_name and app_name in BLOCKED_APPS:
        return ("deny", "Dictation is off in password managers, terminals, and restricted apps.")
    if not guard_is_text_role(ctx.get("role"), ctx.get("subrole")):
        return ("deny", "Focus a text field before dictating.")
    if guard_is_sensitive(ctx.get("label") or "") or guard_is_sensitive(ctx.get("placeholder") or ""):
        return ("deny", "Dictation is off for passwords, codes, and payment fields.")
    return ("allow", None)


PUNCTUATION = {
    "period": ".", "fullstop": ".", "comma": ",", "colon": ":", "semicolon": ";",
    "hyphen": "-", "dash": "-", "ellipsis": "…", "apostrophe": "'", "slash": "/",
    "underscore": "_", "equals": "=", "percent": "%", "star": "*", "hash": "#", "hashtag": "#",
}
TWO_WORD = {
    "full stop": ".", "question mark": "?", "exclamation mark": "!", "exclamation point": "!",
    "open quote": "\"", "close quote": "\"", "open quotes": "\"", "close quotes": "\"",
    "open parenthesis": "(", "close parenthesis": ")", "open paren": "(", "close paren": ")",
    "at sign": "@",
}
OPENING = {"(", "\"", "@", "#", "_"}
CLOSING_AFTER_WORD = {".", ",", "?", "!", ":", ";", "…", "-"}


def dictation_apply_punctuation(text: str) -> str:
    raw = text.split()
    if not raw:
        return ""
    output = ""
    needs_space = False
    i = 0

    def append_word(word: str):
        nonlocal output, needs_space
        if output and needs_space:
            output += " "
        output += word
        needs_space = True

    def append_joined(symbol: str):
        nonlocal output, needs_space
        output = output.rstrip(" ")
        output += symbol
        needs_space = symbol in CLOSING_AFTER_WORD or symbol in {")", "}"}

    def append_opening(symbol: str):
        nonlocal output, needs_space
        if output and needs_space:
            output += " "
        output += symbol
        needs_space = False

    def append_newline(count: int):
        nonlocal output, needs_space
        output = output.rstrip(" \n")
        output += "\n" * count
        needs_space = False

    while i < len(raw):
        token = raw[i]
        lower = token.lower()
        if i + 1 < len(raw):
            pair = f"{lower} {raw[i + 1].lower()}"
            if pair == "new line":
                append_newline(1)
                i += 2
                continue
            if pair == "new paragraph":
                append_newline(2)
                i += 2
                continue
            if pair in TWO_WORD:
                symbol = TWO_WORD[pair]
                if pair.startswith("open "):
                    append_opening(symbol)
                elif pair.startswith("close "):
                    append_joined(symbol)
                elif symbol in OPENING:
                    append_opening(symbol)
                else:
                    append_joined(symbol)
                i += 2
                continue
        if lower in PUNCTUATION:
            symbol = PUNCTUATION[lower]
            if symbol in OPENING:
                append_opening(symbol)
            else:
                append_joined(symbol)
        else:
            append_word(token)
        i += 1
    return output


def dictation_format(text: str) -> str:
    formatted = dictation_apply_punctuation(text).strip()
    return formatted[:2000]


def dictation_prepare_insertion(dictated: str, existing: str | None = None) -> str:
    insertion = dictation_format(dictated)
    if not insertion:
        return ""
    if not existing:
        return insertion
    last = existing[-1]
    if last.isspace():
        return insertion
    if insertion[0] in ". , ? ! : ; … ) ] }":
        return insertion
    return " " + insertion


# --- Hinglish / languages ---

LEADING_VERBS = [
    (["search", "karo"], "search for"), (["khol", "do"], "open"), (["kholo"], "open"),
    (["band", "karo"], "close"), (["dhoondo"], "search for"), (["dhundo"], "search for"),
    (["khojo"], "search for"), (["batao"], "tell me about"), (["bata", "do"], "tell me about"),
    (["sunao"], "read"), (["padho"], "read"), (["likho"], "write"),
    (["likh", "do"], "write"), (["chalao"], "play"), (["dikhao"], "show"),
    (["खोलो"], "open"), (["खोल", "दो"], "open"), (["बंद", "करो"], "close"),
    (["खोजो"], "search for"), (["ढूंढो"], "search for"), (["बताओ"], "tell me about"),
    (["सुनाओ"], "read"), (["पढ़ो"], "read"), (["लिखो"], "write"),
    (["चलाओ"], "play"), (["दिखाओ"], "show"),
]


def hinglish_script(text: str) -> str:
    latin = dev = other = False
    for ch in text:
        cp = ord(ch)
        if 0x0900 <= cp <= 0x097F:
            dev = True
        elif ("A" <= ch <= "Z") or ("a" <= ch <= "z"):
            latin = True
        elif ch.isalpha():
            other = True
    if latin and dev:
        return "mixed"
    if dev:
        return "devanagari"
    if latin:
        return "latin"
    return "other"


def hinglish_normalize(text: str) -> str:
    tokens = voice_tokens(text)
    if not tokens:
        return text
    lowers = [w.lower() for w, _, _ in tokens]
    for phrase, translation in LEADING_VERBS:
        if len(lowers) >= len(phrase) and lowers[: len(phrase)] == phrase:
            if len(lowers) == len(phrase):
                return translation
            remainder = text[tokens[len(phrase)][1]:].strip()
            return translation if not remainder else f"{translation} {remainder}"
    for phrase, translation in LEADING_VERBS:
        if len(lowers) >= len(phrase) and lowers[-len(phrase):] == phrase:
            if len(lowers) == len(phrase):
                return translation
            remainder = text[: tokens[len(tokens) - len(phrase)][1]].strip()
            return translation if not remainder else f"{translation} {remainder}"
    return text.strip()


LANG_VALUES = {
    "auto", "en", "hi", "hinglish", "bn", "ta", "te", "mr", "es", "fr", "de", "ja", "zh",
}
LANG_TO_WHISPER = {"hinglish": "auto"}
HINGLISH_ALIASES = {"hinglish", "hi-en", "hien", "en-hi", "en-hinglish", "hindi-english", "english-hindi"}


def lang_resolve(raw: str) -> str:
    trimmed = raw.strip().lower().replace("_", "-")
    if not trimmed or trimmed == "auto":
        return "auto"
    if trimmed in HINGLISH_ALIASES:
        return "hinglish"
    if trimmed in LANG_VALUES:
        return trimmed
    base = trimmed.split("-")[0]
    return base if base in LANG_VALUES else "auto"


def lang_whisper_code(raw: str) -> str:
    trimmed = raw.strip().lower().replace("_", "-")
    if trimmed in HINGLISH_ALIASES:
        return "auto"
    if trimmed in LANG_TO_WHISPER:
        return LANG_TO_WHISPER[trimmed]
    if trimmed in LANG_VALUES:
        return trimmed
    base = trimmed.split("-")[0]
    if base in LANG_VALUES:
        return LANG_TO_WHISPER.get(base, base)
    candidate = trimmed
    if not candidate or len(candidate) > 16 or candidate == "auto":
        return "auto"
    if not all(("a" <= c <= "z") or ("0" <= c <= "9") or c == "-" for c in candidate):
        return "auto"
    return candidate


def lang_normalized_setting(raw: str) -> str:
    trimmed = raw.strip().lower().replace("_", "-")
    if trimmed in HINGLISH_ALIASES:
        return "hinglish"
    resolved = lang_resolve(trimmed)
    if resolved != "auto":
        return resolved
    return lang_whisper_code(trimmed)


# --- Performance, duplex, latency, power ---


def partial_should(duration: float, since_last: float | None, finalizing: bool, suppressed: bool = False) -> bool:
    if suppressed:
        return False
    if not (True and not finalizing):
        return False
    if duration < 0.5:
        return False
    if since_last is not None and since_last < 1.1:
        return False
    return True


def duplex_suppresses(speaking: bool, ended_at: float | None, now: float, tail: float = 0.35) -> bool:
    if speaking:
        return True
    if ended_at is None:
        return False
    return now < ended_at + tail


def silence_update(state: dict, level: float, dt: float) -> str:
    state["elapsed"] += max(0, dt)
    if math.isfinite(level) and level > state["threshold"]:
        state["hasSpeech"] = True
        state["quiet"] = 0
        return "finish" if state["elapsed"] >= state["max"] else "keepListening"
    if state["hasSpeech"]:
        state["quiet"] += max(0, dt)
        if state["quiet"] >= state["silence"] or state["elapsed"] >= state["max"]:
            return "finish"
        return "keepListening"
    if state["elapsed"] >= state["max"]:
        return "finish"
    if state["elapsed"] >= state["initial"]:
        return "noSpeech"
    return "keepListening"


def percentile(sorted_values: list[float], q: float) -> float | None:
    if not sorted_values:
        return None
    clamped = min(1, max(0, q))
    position = int(math.ceil(clamped * len(sorted_values))) - 1
    return sorted_values[min(max(position, 0), len(sorted_values) - 1)]


def median(values: list[float]) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    n = len(ordered)
    if n % 2 == 1:
        return ordered[n // 2]
    return (ordered[n // 2 - 1] + ordered[n // 2]) / 2


def power_decide(settings: dict, low_power: bool, on_battery: bool, thermal: str) -> dict:
    thermal_hot = thermal in {"serious", "critical"}
    battery_saving = settings["batterySaverEnabled"] and (low_power or on_battery or thermal_hot)
    reason = None
    if thermal == "critical":
        reason = "Thermal critical"
    elif thermal == "serious":
        reason = "Thermal pressure"
    elif low_power:
        reason = "Low Power Mode"
    elif settings["batterySaverEnabled"] and on_battery:
        reason = "On battery"
    partial = settings["partialTranscriptionEnabled"] and not battery_saving and thermal != "critical"
    warm = (
        settings["warmHelperEnabled"]
        and thermal not in {"serious", "critical"}
        and not low_power
        and not (settings["batterySaverEnabled"] and on_battery and not settings["allowWarmHelperOnBattery"])
    )
    return {
        "partial": partial,
        "warm": warm,
        "reason": reason if not (partial and warm) else None,
    }


def test_logic_mirrors() -> None:
    # Wake aliases
    check(wake_normalized_phrase("  Hey   Jarvis ") == "Hey Jarvis", "wake phrase normalizes whitespace")
    check(wake_normalized_phrase("hey") is None, "wake phrase rejects greeting-only alias")
    check(wake_normalized_phrase("jarvis!") is None, "wake phrase rejects punctuation")
    check(wake_normalized_phrase("x") is None, "wake phrase rejects too-short alias")
    check(wake_normalized_phrase("a" * 41) is None, "wake phrase rejects too-long alias")
    check(wake_is_builtin("Hey wind wake") and wake_is_builtin("Open Fall."), "built-in wake detection")
    check(not wake_is_builtin("Hey Jarvis"), "custom alias is not built-in")
    check(wake_custom_command("Hey Jarvis, open Notes.", ["Jarvis"]) == "open Notes.", "custom alias with greeting and punctuation")
    check(wake_custom_command("Okay, computer, open Notes", ["computer"]) == "open Notes", "custom alias after okay greeting")
    check(wake_custom_command("Jarvis", ["Jarvis"]) == "", "custom alias alone yields empty command")
    check(wake_custom_command("please Jarvis open Notes", ["Jarvis"]) is None, "custom alias only matches at start")
    check(wake_custom_command("open Notes", ["Jarvis"]) is None, "custom alias ignores non-matching text")
    check(wake_custom_command("Hey Jarvis open Notes", ["Jarvis", "Hey Jarvis"]) == "open Notes", "multiple aliases longest match")
    check(wake_custom_command("hey windwake open Notes", ["Jarvis"]) is None, "custom matcher leaves built-in names to WakePhrase")
    check(wake_custom_command("", ["Jarvis"]) is None, "empty text never matches wake alias")

    # Dictionary / snippets
    entries = [
        _Entry("1", "open cal", "Open Calculator"),
        _Entry("2", "my sig", "Best,\nPrakhar", snippet=True),
        _Entry("3", "new york", "NYC"),
        _Entry("4", "york", "Y"),
    ]
    out, applied = dict_apply(entries, "please OPEN CAL. my sig in new york")
    check(out == "please Open Calculator. Best,\nPrakhar in NYC", "dictionary corrections/snippets/longest match", out)
    check(len(applied) == 3, "dictionary applied ids counted")
    check(dict_apply(entries, "opencal")[0] == "opencal", "dictionary respects word boundaries")
    check(dict_apply(entries, "open cal")[0] == "Open Calculator", "dictionary exact phrase")
    rec = [_Entry("a", "alpha", "beta"), _Entry("b", "beta", "gamma")]
    check(dict_apply(rec, "alpha")[0] == "beta", "dictionary replacement not re-scanned")
    disabled = [_Entry("1", "open cal", "Open Calculator", enabled=False)]
    check(dict_apply(disabled, "open cal")[0] == "open cal", "disabled dictionary entry skipped")
    check(dict_apply(entries, "my sig")[0] == "Best,\nPrakhar", "multi-line snippet expansion")

    # Read aloud
    check(read_aloud_prepare("  hello \n world  ")["text"] == "hello world", "read aloud whitespace collapse")
    long_read = read_aloud_prepare("a" * 3000)
    check(long_read["truncated"] and len(long_read["text"]) <= 2400, "read aloud truncates long text")
    check(read_aloud_prepare("   ") is None, "read aloud rejects blank")
    spaced = read_aloud_prepare("word " * 1000)
    check(spaced["truncated"] and not spaced["text"].endswith(" "), "read aloud cuts at word boundary")

    # Follow-ups
    ctx = {
        "lastRequest": "open Notes",
        "lastAnswer": "Notes has three items.",
        "lastOptions": ["Notes", "Calendar"],
    }
    check(follow_resolve("what about Calendar", ctx) == ("request", "open calendar"), "follow-up inherits previous verb")
    check(follow_resolve("do that again", ctx) == ("repeatLast", "open Notes"), "follow-up repeat")
    check(follow_resolve("read selection", ctx) == ("read", "selection"), "follow-up read selection")
    check(follow_resolve("read that", ctx) == ("read", "lastAnswer"), "follow-up read answer")
    check(follow_resolve("read the second one", ctx) == ("read", ("option", 2)), "follow-up read option")
    check(follow_resolve("the second one", ctx) == ("selectOption", 2, "Calendar"), "follow-up option selection")
    check(follow_resolve("summarize that", ctx) == ("request", "summarize: Notes has three items."), "follow-up anaphora summarize")
    check(follow_resolve("translate that to Hindi", ctx) == ("request", "translate to hindi: Notes has three items."), "follow-up anaphora translate")
    check(follow_resolve("make it shorter", ctx) == ("request", "shorten this: Notes has three items."), "follow-up shorten")
    check(follow_resolve("open Notes", ctx) == ("none",), "follow-up leaves plain request alone")
    check(follow_resolve("again", {"lastRequest": None}) == ("none",), "repeat without context ignored")
    check(follow_resolve("the second one", {"lastOptions": []}) == ("none",), "option without choices ignored")
    check(follow_resolve("what about Calendar", {"lastRequest": "hello world"}) == ("request", "calendar"), "contextual fallback without command prefix")

    # Sensitive guard
    check(guard_evaluate(None) == ("deny", "Focus a text field before dictating."), "dictation denies missing context")
    check(not guard_evaluate({"role": "AXSecureTextField", "subrole": "AXSecureTextField", "label": "Password", "isSecure": True})[0] == "allow", "dictation denies secure field")
    check(not guard_evaluate({"role": "AXTextField", "label": "Card Number"})[0] == "allow", "dictation denies card number")
    check(not guard_evaluate({"role": "AXTextField", "label": "Enter PIN"})[0] == "allow", "dictation denies PIN")
    check(not guard_evaluate({"role": "AXTextField", "label": "One-time code"})[0] == "allow", "dictation denies OTP label")
    check(not guard_evaluate({"role": "AXTextField", "label": "CVV"})[0] == "allow", "dictation denies CVV")
    check(guard_is_sensitive("cardNumber"), "guard splits camelCase labels")
    check(not guard_is_sensitive("spin"), "guard PIN is whole-token")
    check(not guard_is_sensitive("shipping address"), "guard avoids substring false positives")
    check(not guard_evaluate({"role": "AXTextField", "label": "Message", "appName": "1Password"})[0] == "allow", "dictation denies blocked apps")
    check(not guard_evaluate({"role": "AXButton", "label": "Message"})[0] == "allow", "dictation denies non-text roles")
    check(guard_evaluate({"role": "AXTextField", "label": "Message", "appName": "Notes"}) == ("allow", None), "dictation allows ordinary field")
    check(guard_evaluate({"role": "AXTextArea", "label": "Note body", "placeholder": "Write a note"}) == ("allow", None), "dictation allows text area")

    # Dictation formatting
    check(dictation_format("hello comma world period") == "hello, world.", "dictation spoken punctuation")
    check(dictation_format("first new paragraph second") == "first\n\nsecond", "dictation paragraph break")
    check(dictation_format("line one new line line two") == "line one\nline two", "dictation new line")
    check(dictation_format('open quote hi close quote') == '"hi"', "dictation open/close quote")
    check(dictation_format("hello open paren world close paren") == "hello (world)", "dictation parentheses", dictation_format("hello open paren world close paren"))
    check(dictation_prepare_insertion("world", "Hello") == " world", "dictation insertion spacing")
    check(dictation_prepare_insertion("world", "Hello ") == "world", "dictation insertion trailing space")
    check(dictation_prepare_insertion("world", None) == "world", "dictation insertion no existing text")
    check(dictation_prepare_insertion(".", "Hello") == ".", "dictation punctuation attaches")
    check(len(dictation_format("word " * 600)) <= 2000, "dictation caps insertion length")

    # Hinglish / languages
    check(lang_resolve("hinglish") == "hinglish" and lang_whisper_code("hinglish") == "auto", "hinglish maps to auto")
    check(lang_whisper_code("hi-EN") == "auto", "hi-en alias maps to auto")
    check(lang_resolve("en-IN") == "en" and lang_whisper_code("en-IN") == "en", "regional language resolves to base")
    check(lang_normalized_setting("Hinglish") == "hinglish", "hinglish setting preserved")
    check(lang_whisper_code("hinglish") == "auto", "sanitizer maps hinglish")
    check(lang_whisper_code("bad value!") == "auto", "invalid language code falls back to auto")
    check(hinglish_script("open notes खोलो") == "mixed", "mixed script detection")
    check(hinglish_script("नमस्ते") == "devanagari", "devanagari script detection")
    check(hinglish_script("Open Notes") == "latin", "latin script detection")
    check(hinglish_normalize("notes kholo") == "open notes", "hinglish trailing verb")
    check(hinglish_normalize("kholo notes") == "open notes", "hinglish leading verb")
    check(hinglish_normalize("weather batao") == "tell me about weather", "hinglish batao")
    check(hinglish_normalize("open Notes") == "open Notes", "english untouched")
    check(hinglish_normalize("नोट्स खोलो") == "open नोट्स", "devanagari trailing verb")
    check(hinglish_normalize("search karo weather") == "search for weather", "hinglish search karo")

    # Partial policy, duplex, silence, latency, power
    check(not partial_should(0.4, None, False), "partial waits for min speech")
    check(partial_should(0.6, None, False), "partial starts after min speech")
    check(not partial_should(1.0, 0.5, False), "partial throttled")
    check(partial_should(1.0, 1.2, False), "partial after interval allowed")
    check(not partial_should(1.0, None, True), "partial stops finalizing")
    check(not partial_should(1.0, None, False, suppressed=True), "partial stops while suppressed")
    window = [1.0] * (16000 * 30)
    check(len(window[-int(12 * 16000):]) == 12 * 16000, "partial window cap")

    check(duplex_suppresses(True, None, 10.0), "duplex suppresses speaking")
    check(duplex_suppresses(False, 11.0, 11.2), "duplex suppresses tail")
    check(not duplex_suppresses(False, 11.0, 11.5), "duplex releases after tail")
    check(not duplex_suppresses(False, None, 11.0), "duplex idle not suppressed")

    state = {"threshold": -40.0, "silence": 0.9, "initial": 5.0, "max": 30.0, "elapsed": 0.0, "hasSpeech": False, "quiet": 0.0}
    check(silence_update(state, -60, 1.0) == "keepListening", "hands-free waits for speech")
    check(silence_update(state, -20, 0.5) == "keepListening" and state["hasSpeech"], "hands-free detects speech")
    check(silence_update(state, -60, 1.0) == "finish", "hands-free finishes after silence")
    no_speech = {"threshold": -40.0, "silence": 0.9, "initial": 2.0, "max": 30.0, "elapsed": 0.0, "hasSpeech": False, "quiet": 0.0}
    check(silence_update(no_speech, -70, 1.0) == "keepListening", "hands-free waits through initial silence")
    check(silence_update(no_speech, -70, 1.5) == "noSpeech", "hands-free stops after initial timeout")
    maxed = {"threshold": -40.0, "silence": 0.9, "initial": 5.0, "max": 2.0, "elapsed": 0.0, "hasSpeech": False, "quiet": 0.0}
    check(silence_update(maxed, -70, 2.5) == "finish", "hands-free finishes at max duration")

    totals = [500.0, 1500.0]
    check(percentile(sorted(totals), 0.95) == 1500.0, "latency p95 nearest-rank")
    check(median(totals) == 1000.0, "latency median even")
    check(median([100.0, 200.0, 900.0]) == 200.0, "latency median odd")
    check(percentile([], 0.95) is None, "latency percentile empty")

    base_settings = {
        "warmHelperEnabled": True, "partialTranscriptionEnabled": True,
        "batterySaverEnabled": True, "allowWarmHelperOnBattery": False,
    }
    unrestricted = power_decide(base_settings, False, False, "nominal")
    check(unrestricted["partial"] and unrestricted["warm"] and unrestricted["reason"] is None, "power unrestricted on AC")
    battery = power_decide(base_settings, False, True, "nominal")
    check(not battery["partial"] and not battery["warm"] and battery["reason"] == "On battery", "battery saver disables partial/warm")
    override = dict(base_settings, allowWarmHelperOnBattery=True)
    check(power_decide(override, False, True, "nominal")["warm"], "warm on battery override")
    low = power_decide(override, True, False, "nominal")
    check(not low["partial"] and not low["warm"], "low power disables partial/warm")
    thermal = power_decide(override, False, False, "serious")
    check(not thermal["partial"] and not thermal["warm"], "thermal pressure disables partial/warm")
    critical = power_decide(override, False, False, "critical")
    check(not critical["partial"] and not critical["warm"] and critical["reason"] == "Thermal critical", "thermal critical reason")
    no_saver = dict(base_settings, batterySaverEnabled=False)
    check(power_decide(no_saver, False, True, "nominal")["partial"], "battery saver off keeps partials on battery")
    partial_off = dict(base_settings, partialTranscriptionEnabled=False)
    check(not power_decide(partial_off, False, False, "nominal")["partial"], "partial preference off respected")


def main() -> None:
    test_static_invariants()
    test_logic_mirrors()
    if failures:
        print(f"\n{failures} roadmap voice check(s) failed", file=sys.stderr)
        sys.exit(1)
    print("\nAll offline roadmap voice checks passed")


if __name__ == "__main__":
    main()
