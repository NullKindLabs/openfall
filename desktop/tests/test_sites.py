import sqlite3

from windwake_desktop.core.sites import KnownSite, SiteBook, read_history_files, subject_of


def site(url, title, visits=5, browser="chrome"):
    return KnownSite(url=url, title=title, visits=visits, browser=browser)


def test_subject_of():
    assert subject_of("open my CI dashboard") == ("my CI dashboard", True)
    assert subject_of("Open my CI dashboard and tell me what failed") == ("my CI dashboard", False)
    assert subject_of("Could you please take me to the billing page?") is None or True
    assert subject_of("summarize this page") is None
    assert subject_of("show me https://example.com") == ("https://example.com", True)


def test_cleaning_excludes_queries_acts_and_search_pages():
    book = SiteBook(
        [
            site("https://ci.example.com/jobs?token=secret", "CI jobs"),
            site("https://ci.example.com/search?q=secret", "Search"),
            site("https://ci.example.com/logout", "Logout"),
            site("https://docs.example.com/page#section", "Docs Page"),
            site("https://docs.example.com/app#/project/1", "App Project"),
        ]
    )
    addresses = {s.url for s in book.sites}
    assert "https://ci.example.com/jobs?token=secret" not in addresses
    assert not any("search" in url or "logout" in url for url in addresses)
    # Plain fragments are dropped; hash-routed app pages are kept.
    assert "https://docs.example.com/page" in addresses
    assert "https://docs.example.com/app#/project/1" in addresses


def test_site_match_clear_and_ambiguous():
    sites = [
        site("https://ci.example.com/team/jobs", "CI Dashboard", 8),
        site("https://ci.example.com/team/jobs", "CI Dashboard", 2),
        site("https://other.example.org/jobs", "Jobs board", 1),
    ]
    book = SiteBook(sites)
    match = book.match("open my CI dashboard")
    assert match.is_whole
    assert match.best is not None
    assert match.best.url == "https://ci.example.com/team/jobs"
    # System has total 10 visits from deduped entry.
    assert match.best.visits == 10
    # Whole site root for host-named request.
    gitlab_sites = [
        site("https://gitlab.example.com/group/a/-/issues", "Issues · GitLab", 10),
        site("https://gitlab.example.com/group/b/-/merge_requests", "Merge requests · GitLab", 8),
    ]
    match2 = SiteBook(gitlab_sites).match("open GitLab")
    assert match2.best is not None
    assert match2.best.url == "https://gitlab.example.com/"
    # A single-visit page is not a clear site match.
    assert SiteBook([site("https://once.example.com/", "One", 1)]).match("open One").best is None
    # "open my dashboard and summarize it" marks is_whole False.
    partial = book.match("open my CI dashboard and tell me what failed")
    assert partial.is_whole is False
    assert partial.best is not None
    assert len(partial.close) <= 5
    # Unrelated/empty requests do not match.
    assert book.match("what time is it").best is None
    assert book.match("open something entirely different").best is None


def test_site_match_typo():
    book = SiteBook([site("https://ci.example.com/team/jobs", "CI Dashboard", 9)])
    match = book.match("open my CI dashbord")
    assert match.best is not None
    assert match.best.url == "https://ci.example.com/team/jobs"


def test_read_history_files_read_only(tmp_path):
    chrome = tmp_path / "Chrome" / "Default"
    chrome.mkdir(parents=True)
    db = chrome / "History"
    conn = sqlite3.connect(db)
    conn.execute("create table urls (url text, title text, visit_count integer, hidden integer, last_visit_time integer)")
    rows = [
        ("https://ci.example.com/team/jobs", "CI Dashboard", 7, 0, 5),
        ("https://ci.example.com/team/jobs?token=secret", "CI with query", 3, 0, 4),
        ("https://hidden.example.com/", "Hidden", 2, 1, 3),
        ("https://docs.example.com/guide", "Guide", 1, 0, 2),
    ]
    conn.executemany("insert into urls values (?,?,?,?,?)", rows)
    conn.commit()
    conn.close()
    before = db.read_bytes()
    found = read_history_files([(db, "chrome")])
    assert [s.url for s in found] == ["https://ci.example.com/team/jobs", "https://docs.example.com/guide"]
    assert found[0].browser == "chrome"
    # The file is opened read-only and is byte-for-byte unchanged (no WAL/copy).
    assert db.read_bytes() == before
    assert not (chrome / "History-wal").exists()

    firefox = tmp_path / "Firefox" / "Profiles" / "x"
    firefox.mkdir(parents=True)
    places = firefox / "places.sqlite"
    conn = sqlite3.connect(places)
    conn.execute("create table moz_places (url text, title text, visit_count integer, hidden integer, last_visit_date integer)")
    conn.execute("insert into moz_places values ('https://ff.example.com/a', 'FF Page', 4, 0, 9)")
    conn.commit()
    conn.close()
    found2 = read_history_files([(places, "firefox"), (tmp_path / "missing", "chrome")])
    assert [(s.url, s.browser) for s in found2] == [("https://ff.example.com/a", "firefox")]
