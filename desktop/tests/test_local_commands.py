from windwake_desktop.core.local_commands import local_action, parse_percentage
from windwake_desktop.core.task_phase import ApprovalDetails


def test_percentage_examples():
    p = parse_percentage("What is 12.5% of 8,500?")
    assert p is not None
    assert p.expression == "12.5% of 8500"
    assert p.result == "1062.5"
    assert parse_percentage("calculate 15 percent of 8500").result == "1275"
    assert parse_percentage("how much is 20% of 50?").result == "10"
    assert parse_percentage("what is 0.1% of 3").result == "0.003"
    assert parse_percentage("what is 12.5% of 8500 and open Calculator").open_calculator is True
    assert parse_percentage("what is the weather") is None
    assert parse_percentage("what is 12% of") is None
    assert parse_percentage("what is 12% of 50 plus 3") is None


def test_local_open_and_search_actions():
    installed = ["Calculator", "Files", "Firefox", "Google Chrome", "Terminal"]
    action = local_action("Open Calculator", installed)
    assert action.kind == "open" and action.app == "Calculator"
    assert local_action("please launch chrome", installed).app == "Google Chrome"
    assert local_action("open calculator.", installed).app == "Calculator"
    # Negation and unsafe or blocked names never become local actions.
    assert local_action("don't open Calculator", installed) is None
    assert local_action("open Terminal", installed) is None
    assert local_action("open ../../bin/sh", installed) is None
    assert local_action("open unknownapp", installed) is None
    # Search commands keep protected queries intact and validate them.
    search = local_action("search for C++ & Swift", installed)
    assert search.kind == "search" and search.query == "C++ & Swift"
    assert search.url == "https://www.google.com/search?q=C%2B%2B%20%26%20Swift"
    assert local_action("google SwiftUI", installed).query == "SwiftUI"
    assert local_action("search the web for ", installed) is None
    assert local_action("search for cats\nand dogs", installed) is None


def test_local_click_and_scroll_are_conservative():
    installed = ["Calculator"]
    click = local_action("click Save", installed)
    assert click.kind == "click" and click.label == "Save"
    assert local_action("click Save and then open Calculator", installed) is None
    assert local_action("click", installed) is None
    scroll = local_action("scroll down", installed)
    assert scroll.kind == "scroll" and scroll.direction == "down"
    assert local_action("scroll sideways", installed) is None
    assert local_action("new tab", installed) is None


def test_approval_details_quotes():
    d = ApprovalDetails.parse('Click “Save”', "This may be hard to undo.")
    assert d.destination == "Save"
    d2 = ApprovalDetails.parse('Type “a” and “b” in “Note”', "Return may send.")
    assert d2.action == "Type text" and d2.payload == "a” and “b" and d2.destination == "Note"
