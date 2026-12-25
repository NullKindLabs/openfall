import pytest

from windwake_desktop.core.intake import (
    CommandIntake,
    CommandLanguage,
    WebSearch,
    canonical_phrase,
    validate_answer,
    validate_typed_request,
)
from windwake_desktop.core.types import InputBlocked, Problem


def test_partial_transcripts_are_drafts_and_never_run():
    intake = CommandIntake()
    assert intake.receive("open fire", "a", is_final=False, busy=False).kind == "draft"
    # A new draft id invalidates the earlier draft id.
    d = intake.receive("open firefox", "b", is_final=False, busy=False)
    assert d.kind == "draft" and d.text == "open firefox"
    # Late final for the superseded id is ignored.
    assert intake.receive("open fire", "a", is_final=True, busy=False).kind == "ignore"
    final = intake.receive("open firefox", "b", is_final=True, busy=False)
    assert final.kind == "preview" and final.text == "open firefox"
    # Duplicate final and late drafts for a consumed id are ignored.
    assert intake.receive("open firefox", "b", is_final=True, busy=False).kind == "ignore"
    assert intake.receive("open fire", "b", is_final=False, busy=False).kind == "ignore"


def test_busy_drafts_do_not_replace_and_finals_are_ignored():
    intake = CommandIntake()
    assert intake.receive("open calc", "a", is_final=False, busy=True).kind == "draft"
    assert intake.receive("open calculator", "b", is_final=True, busy=True).kind == "ignore"
    # Stop phrases still work while busy.
    assert intake.receive("stop", "c", is_final=True, busy=True).kind == "stop"
    assert intake.receive("Stop, Windwake!", "d", is_final=True, busy=True).kind == "stop"
    # Never mind is also a stop phrase.
    assert intake.receive("never mind", "e", is_final=True, busy=False).kind == "stop"


def test_voice_approval_is_never_consent():
    intake = CommandIntake()
    for index, phrase in enumerate(["yes", "Approve", "confirm", "send", "go ahead", "run remaining steps"]):
        decision = intake.receive(phrase, f"id-{index}", is_final=True, busy=False)
        assert decision.kind == "blocked", phrase
        assert "voice approval" in (decision.reason or "")


def test_unsafe_or_too_long_input_blocked():
    intake = CommandIntake()
    assert intake.receive("", "a", is_final=True, busy=False).kind == "ignore"
    assert intake.receive("   ", "b", is_final=True, busy=False).kind == "ignore"
    assert intake.receive("open\nnotes", "c", is_final=True, busy=False).kind == "blocked"
    assert intake.receive("open\u202enotes", "d", is_final=True, busy=False).kind == "blocked"
    assert intake.receive("open\x07notes", "e", is_final=True, busy=False).kind == "blocked"
    assert intake.receive("x" * 1001, "f", is_final=True, busy=False).kind == "blocked"
    # 1000 characters is accepted.
    assert intake.receive("x" * 1000, "g", is_final=True, busy=False).kind == "preview"


def test_command_language_conservative_normalization():
    assert CommandLanguage.normalize("Could you please launch Safari?") == "open Safari"
    assert CommandLanguage.normalize("Please open Calculator, then launch Text Edit.") == "open Calculator then open TextEdit"
    assert CommandLanguage.normalize("Could you please open new tab, and then scroll up the page?") == "new tab then scroll up"
    assert CommandLanguage.normalize("open Safari then open Calculator") == "open Safari then open Calculator"
    # Protected payloads, negations and unknown text stay untouched (trimmed only).
    assert CommandLanguage.normalize("  search for cats  ") == "search for cats"
    assert CommandLanguage.normalize("Google cats") == "Google cats"
    assert CommandLanguage.normalize("click Save and then open Safari") == "click Save and then open Safari"
    assert CommandLanguage.normalize("don't open Safari") == "don't open Safari"
    assert CommandLanguage.normalize("open Safari") == "open Safari"
    assert CommandLanguage.normalize("Open Firefox") == "Open Firefox"
    assert CommandLanguage.normalize("tell me a joke") == "tell me a joke"
    assert CommandLanguage.normalize("   ") == ""


def test_web_search_validation_and_fixed_url():
    assert WebSearch.url_for("C++ & Swift") == "https://www.google.com/search?q=C%2B%2B%20%26%20Swift"
    with pytest.raises(Problem):
        WebSearch.validate_query("")
    with pytest.raises(Problem):
        WebSearch.validate_query("x" * 257)
    with pytest.raises(Problem):
        WebSearch.validate_query("cats\nand dogs")
    with pytest.raises(Problem):
        WebSearch.validate_query("cats\u202edogs")


def test_typed_request_and_answer_validation():
    assert validate_typed_request("  open Notes  ") == "open Notes"
    for bad in ("", "   ", "open\nnotes", "open\u200fnotes", "x" * 1001):
        with pytest.raises(InputBlocked):
            validate_typed_request(bad)
    assert validate_answer(" Sam Lee ") == "Sam Lee"
    for bad in ("", "a\nb", "a\x01b", "x" * 2001):
        with pytest.raises(InputBlocked):
            validate_answer(bad)


def test_canonical_phrase():
    assert canonical_phrase("  Please, STOP, windwake!  ") == "stop windwake"
    assert canonical_phrase("Please stop please") == "stop"
