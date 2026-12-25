import pytest

from windwake_desktop.core.policy import (
    AgentPolicy,
    Approvals,
    apps_named,
    comes_from_goal,
    is_blocked,
    is_blocked_executable,
    is_private,
    is_risky,
    mentioned_apps,
    resolve_app,
    words,
)
from windwake_desktop.core.sites import KnownSite
from windwake_desktop.core.task_phase import ActivitySource, ApprovalDetails, PhaseKind, TaskPhase, classify_stopped
from windwake_desktop.core.types import AgentKey, AgentStep, ControlKind, ScreenControl, ScreenState

CALC = ScreenState(
    app="Calculator",
    window="Calculator",
    lines=(
        ScreenControl(1, ControlKind.BUTTON, "1"),
        ScreenControl(2, ControlKind.BUTTON, "Delete"),
        ScreenControl(3, ControlKind.BUTTON, "Send"),
        ScreenControl(4, ControlKind.BUTTON, "Buy now"),
        ScreenControl(5, ControlKind.FIELD, "Search", value="cats"),
        ScreenControl(6, ControlKind.FIELD, "Password", is_secure=True),
        ScreenControl(7, ControlKind.BUTTON, ""),
        ScreenControl(8, ControlKind.LINK, "A very long documentation link title that opens a page"),
    ),
)


def test_blocked_apps_and_executables():
    for name in ("Terminal", "Command Prompt", "PowerShell", "1Password", "System Settings", "Windwake", "KeePassXC"):
        assert is_blocked(name), name
    assert is_blocked("cmd.exe")
    assert not is_blocked("Firefox")
    assert not is_blocked("Calculator")
    assert not is_blocked("Files")
    assert is_blocked_executable("C:\\Windows\\System32\\cmd.exe")
    assert is_blocked_executable("/usr/bin/gnome-terminal-server")
    assert is_blocked_executable("msedge.exe") is False


def test_words_risky_and_goal_words():
    assert words("Hello, World! 42") == ["hello", "world", "42"]
    assert is_risky("Send message")
    assert is_risky("Sign in")
    assert not is_risky("Cancel")
    assert comes_from_goal("weather in Paris", "find the weather in Paris")
    assert not comes_from_goal("my password", "find the weather")


def test_private_hosts():
    for host in ("localhost", "printer.local", "10.1.2.3", "127.0.0.1", "192.168.1.4", "172.20.1.2", "intranet", "::1"):
        assert is_private(host), host
    for host in ("example.com", "8.8.8.8", "172.32.0.1"):
        assert not is_private(host), host


def test_app_resolution_and_safe_names():
    installed = ["Firefox", "Google Chrome", "Files", "Calculator"]
    assert resolve_app("chrome", installed) == "Google Chrome"
    assert resolve_app("Google Chrome", installed) == "Google Chrome"
    assert resolve_app("terminal", installed + ["Terminal"]) is None
    assert resolve_app("Firefox; rm -rf /", installed) is None
    assert resolve_app("--help", installed) is None
    assert resolve_app("not installed", installed) is None
    assert resolve_app("calcuator", installed) is None
    assert set(apps_named("open Calculator and check Files", installed)) == {"Calculator", "Files"}
    assert mentioned_apps("open Windwake", ["Windwake"]) == []
    assert resolve_app("vs code", ["Visual Studio Code"]) == "Visual Studio Code"


def test_open_blocked_refused():
    verdict = AgentPolicy.judge(AgentStep.open("Terminal"), CALC, "open terminal", {"Calculator"})
    assert verdict[0] == "refuse"


def test_url_rules():
    known = [KnownSite("https://ci.example.com/team/jobs", "CI jobs", 5), KnownSite("http://home.lan/dash", "Home", 3)]
    screen = ScreenState(app="Firefox", window="", is_browser=True, lines=())
    # https named plain address allowed
    assert AgentPolicy.judge(AgentStep.go_to("https://example.com/docs"), screen, "open https://example.com/docs", {"Firefox"})[0] == "allow"
    # unnamed https address asks
    verdict = AgentPolicy.judge(AgentStep.go_to("https://example.com/docs"), screen, "find docs", {"Firefox"})
    assert verdict == ("confirm", "You did not name this address in your request.")
    # public plain http refused
    assert AgentPolicy.judge(AgentStep.go_to("http://example.com/"), screen, "open example.com", {"Firefox"})[0] == "refuse"
    # private http allowed when named
    assert AgentPolicy.judge(AgentStep.go_to("http://printer.local/status"), screen, "open printer.local", {"Firefox"})[0] == "allow"
    # exact known site allowed even if not named
    assert AgentPolicy.judge(AgentStep.go_to("https://ci.example.com/team/jobs"), screen, "work", {"Firefox"}, known)[0] == "allow"
    # known origin plain allowed
    assert AgentPolicy.judge(AgentStep.go_to("https://ci.example.com/other"), screen, "work", {"Firefox"}, known)[0] == "allow"
    # query on known origin asks; with everyday off it is refused
    q = AgentStep.go_to("https://ci.example.com/other?token=1")
    assert AgentPolicy.judge(q, screen, "work", {"Firefox"}, known)[0] == "confirm"
    assert AgentPolicy.decide(q, screen, "work", {"Firefox"}, known, Approvals(everyday=False, serious=True))[0] == "refuse"
    # acting path refused with everyday off
    act = AgentStep.go_to("https://ci.example.com/logout")
    assert AgentPolicy.decide(act, screen, "work", {"Firefox"}, known, Approvals(everyday=False, serious=True))[0] == "refuse"
    # only http/https and no credentials
    assert AgentPolicy.judge(AgentStep.go_to("file:///etc/passwd"), screen, "open", set())[0] == "refuse"
    assert AgentPolicy.judge(AgentStep.go_to("https://user:pw@example.com/"), screen, "open", set())[0] == "refuse"


def test_click_type_press_rules():
    granted = {"Calculator"}
    # first action in ungranted app asks
    assert AgentPolicy.judge(AgentStep.click(1), CALC, "click 1", set())[0] == "confirm"
    # secure controls always refused
    assert AgentPolicy.judge(AgentStep.click(6), CALC, "click password", granted)[0] == "refuse"
    assert AgentPolicy.judge(AgentStep.type_into(6, "secret"), CALC, "type secret", granted)[0] == "refuse"
    # password value never rendered
    rendered = CALC.rendered
    assert "(password, off limits)" in rendered
    # unnamed control asks
    assert AgentPolicy.judge(AgentStep.click(7), CALC, "click 7", granted) == ("confirm", "This control has no name.")
    # risky label asks (everyday)
    assert AgentPolicy.judge(AgentStep.click(2), CALC, "click 2", granted) == ("confirm", "This may be hard to undo.")
    # long link opens a page
    assert AgentPolicy.judge(AgentStep.click(8), CALC, "click 8", granted)[0] == "allow"
    # type in text field allowed; submit ask; newline into single-line field refused
    assert AgentPolicy.judge(AgentStep.type_into(5, "cats"), CALC, "cats", granted)[0] == "allow"
    assert AgentPolicy.judge(AgentStep.type_into(5, "cats", submit=True), CALC, "cats", granted)[0] == "allow"
    assert AgentPolicy.judge(AgentStep.type_into(5, "other", submit=True), CALC, "cats", granted)[0] == "confirm"
    assert AgentPolicy.judge(AgentStep.type_into(5, "a\nb"), CALC, "a", granted)[0] == "refuse"
    assert AgentPolicy.judge(AgentStep.type_into(1, "x"), CALC, "x", granted)[0] == "refuse"
    assert AgentPolicy.judge(AgentStep.press(AgentKey.ENTER), CALC, "x", granted) == ("confirm", "Return may submit or send something.")
    assert AgentPolicy.judge(AgentStep.press(AgentKey.CLOSE_TAB), CALC, "x", granted) == ("confirm", "This closes a tab.")
    assert AgentPolicy.judge(AgentStep.press(AgentKey.TAB), CALC, "x", granted)[0] == "allow"
    assert AgentPolicy.judge(AgentStep.wait(), CALC, "x", set())[0] == "allow"


def test_everyday_off_and_serious_approvals():
    everydays_off = Approvals(everyday=False, serious=True)
    # Unknown app not named in the request is refused (model cannot act blindly).
    verdict = AgentPolicy.decide(AgentStep.click(1), CALC, "do it", set(), approvals=everydays_off)
    assert verdict[0] == "refuse" and "not part of this task" in verdict[1]
    # Named/opened app is used without asking for ordinary actions.
    assert AgentPolicy.decide(AgentStep.click(1), CALC, "open calculator and press 1", {"Calculator"}, approvals=everydays_off)[0] == "allow"
    # Serious action not asked for still asks.
    verdict = AgentPolicy.decide(AgentStep.click(2), CALC, "press 1", {"Calculator"}, approvals=everydays_off)
    assert verdict[0] == "confirm" and "hard to undo" in verdict[1]
    # Asked for in the request -> allowed.
    assert AgentPolicy.decide(AgentStep.click(2), CALC, "delete it", {"Calculator"}, approvals=everydays_off)[0] == "allow"
    # Spending always asks unless... buying is always a serious reason.
    assert AgentPolicy.decide(AgentStep.click(4), CALC, "click buy now", {"Calculator"}, approvals=everydays_off)[0] == "confirm"
    # Everyday mode asks first action in app.
    assert AgentPolicy.decide(AgentStep.click(1), CALC, "press 1", set(), approvals=Approvals.all())[0] == "confirm"


def test_type_serious_reasons_and_browser_text():
    browser = ScreenState(
        app="Firefox",
        window="Example",
        is_browser=True,
        lines=(
            ScreenControl(1, ControlKind.FIELD, "Search", is_search=True),
            ScreenControl(2, ControlKind.FIELD, "Comment", value=""),
            ScreenControl(3, ControlKind.AREA, "Message", value="hello"),
            ScreenControl(4, ControlKind.BUTTON, "Send", is_browser_ui=False),
        ),
    )
    approvals = Approvals(everyday=False, serious=True)
    # Search field submit with goal words allowed
    assert AgentPolicy.decide(AgentStep.type_into(1, "weather paris", True), browser, "weather in paris", {"Firefox"}, approvals=approvals)[0] == "allow"
    verdict = AgentPolicy.decide(AgentStep.type_into(2, "buy now"), browser, "read this page", {"Firefox"}, approvals=approvals)
    assert verdict[0] == "confirm"
    # Return after a message draft asks unless the request wants a message sent
    assert AgentPolicy.serious_reason(AgentStep.press(AgentKey.ENTER), browser, "read the page") is not None
    assert AgentPolicy.serious_reason(AgentStep.press(AgentKey.ENTER), browser, "send the message") is None


def test_task_phase_mapping_and_approval_parse():
    phase = TaskPhase.needs_approval(ApprovalDetails.parse('Click “Send”', "This may be hard to undo."))
    assert phase.kind == PhaseKind.NEEDS_APPROVAL
    assert phase.badge_text == "Needs approval"
    assert phase.approval.action == "Click control"
    assert phase.approval.destination == "Send"
    assert phase.approval.reason == "This may be hard to undo."
    assert phase.source == ActivitySource.WAITING_FOR_USER
    details = ApprovalDetails.parse('Type “hello” in “Search” and press Return', "Return may send.")
    assert details.action == "Type and press Return"
    assert details.destination == "Search"
    assert details.payload == "hello"
    go = ApprovalDetails.parse("Go to https://example.com/path", "You did not name this address.")
    assert go.action == "Open web address" and go.destination == "example.com"
    unknown = ApprovalDetails.parse("Something odd", "because")
    assert unknown.action == "Something odd"
    assert classify_stopped("Stopped with Esc.").kind == PhaseKind.CANCELLED
    assert classify_stopped("Stopped.").kind == PhaseKind.CANCELLED
    assert classify_stopped("The provider rejected the key.").kind == PhaseKind.FAILED
    assert TaskPhase.preparing().source == ActivitySource.REMOTE_REQUEST
    assert TaskPhase.preparing(1.0).source == ActivitySource.LOCAL_PROCESSING
