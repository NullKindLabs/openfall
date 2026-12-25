import json
import os
import sys
import uuid
from pathlib import Path

import pytest

from windwake_desktop.core.providers import LOCAL, OPENAI_COMPATIBLE, ProviderSettings
from windwake_desktop.core.storage import (
    CatalogCache,
    MemorySecretStore,
    Preferences,
    PreferencesStore,
    app_data_dir,
)
from windwake_desktop.core.providers import CatalogSnapshot, ModelDescriptor
from windwake_desktop.platform.secrets import LinuxSecretStore, UnavailableKeyStore, select_secret_store
from wwtest_helpers import StubAdapter


def test_preferences_roundtrip_privacy_and_permissions(tmp_path):
    path = tmp_path / "cfg" / "prefs.json"
    store = PreferencesStore(path)
    defaults = store.load()
    assert defaults.appearance == "dark"
    assert defaults.approvals_everyday is False and defaults.approvals_serious is True
    assert defaults.uses_browser_history is True
    assert defaults.provider.provider_id == LOCAL

    prefs = Preferences(
        appearance="light",
        reduce_motion=True,
        provider=ProviderSettings(
            provider_id=OPENAI_COMPATIBLE,
            endpoints={OPENAI_COMPATIBLE: "https://api.example.com/v1", LOCAL: "http://127.0.0.1:1234/v1"},
            models={OPENAI_COMPATIBLE: "m1", LOCAL: "local-m"},
        ),
        approvals_everyday=True,
        approvals_serious=True,
        uses_browser_history=False,
        hotkey_enabled=False,
        remote_notice_ack=True,
        speech_engine="/opt/whisper-cli",
        speech_model="/models/ggml.bin",
        speech_language="en",
    )
    store.save(prefs)
    raw_text = path.read_text()
    assert "api_key" not in raw_text.lower() and "secret" not in raw_text.lower()
    if os.name != "nt":
        assert (path.stat().st_mode & 0o777) == 0o600
        assert (path.parent.stat().st_mode & 0o777) == 0o700
    # No temp files are left behind.
    assert [p.name for p in path.parent.iterdir()] == ["prefs.json"]
    loaded = PreferencesStore(path).load()
    assert loaded.appearance == "light" and loaded.reduce_motion is True
    assert loaded.provider.provider_id == OPENAI_COMPATIBLE
    assert loaded.provider.endpoints[OPENAI_COMPATIBLE] == "https://api.example.com/v1"
    assert loaded.provider.models[OPENAI_COMPATIBLE] == "m1"
    assert loaded.approvals_everyday is True
    assert loaded.uses_browser_history is False
    assert loaded.hotkey_enabled is False and loaded.remote_notice_ack is True
    assert loaded.speech_engine == "/opt/whisper-cli" and loaded.speech_language == "en"


def test_corrupt_or_invalid_preferences_fall_back_safely(tmp_path):
    path = tmp_path / "prefs.json"
    path.write_text("{not json", encoding="utf-8")
    assert PreferencesStore(path).load().appearance == "dark"
    path.write_text(json.dumps({"appearance": "neon", "approvals_serious": "yes", "provider": {"provider_id": "evil"}, "speech_language": ""}))
    loaded = PreferencesStore(path).load()
    assert loaded.appearance == "dark"
    assert loaded.approvals_serious is True
    assert loaded.provider.provider_id == LOCAL
    assert loaded.speech_language == "auto"


def test_catalog_cache_persists_non_secret_catalog(tmp_path):
    cache = CatalogCache(tmp_path / "catalogs.json")
    assert cache.load(LOCAL) is None
    snap = CatalogSnapshot(LOCAL, "http://127.0.0.1:11434/v1", [ModelDescriptor("m1", "Model One", "test")], 1700000000.0)
    cache.save(snap)
    loaded = CatalogCache(tmp_path / "catalogs.json").load(LOCAL)
    assert loaded is not None
    assert loaded.provider_id == LOCAL and loaded.base_url == snap.base_url
    assert [m.id for m in loaded.models] == ["m1"]
    assert loaded.is_from_cache is True
    raw = (tmp_path / "catalogs.json").read_text()
    assert "api_key" not in raw.lower() and "authorization" not in raw.lower()


def test_app_data_dir_honours_override(monkeypatch, tmp_path):
    monkeypatch.setenv("WINDWAKE_HOME", str(tmp_path / "custom"))
    assert app_data_dir() == tmp_path / "custom"
    monkeypatch.delenv("WINDWAKE_HOME")
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "xdg"))
    if sys.platform.startswith("linux"):
        assert app_data_dir() == tmp_path / "xdg" / "Windwake"


def test_linux_secret_service_roundtrip_when_available():
    if not sys.platform.startswith("linux"):
        pytest.skip("Linux keyring test")
    store = LinuxSecretStore()
    if not store.available:
        pytest.skip("Secret Service is not available in this session")
    provider_id = "test-" + uuid.uuid4().hex
    secret = "sk-test-only-value-1234567890"
    try:
        store.save(provider_id, secret)
        assert store.load(provider_id) == secret
        store.delete(provider_id)
        assert store.load(provider_id) is None
    finally:
        store.delete(provider_id)


def test_unavailable_store_and_select_factory():
    store = UnavailableKeyStore()
    assert store.available is False and store.load("x") is None
    with pytest.raises(RuntimeError):
        store.save("x", "y")
    selected = select_secret_store()
    assert hasattr(selected, "available") and hasattr(selected, "backend_name")


def test_controller_persists_non_secret_preferences(tmp_path):
    from windwake_desktop.ui.controller import AppController
    from PySide6.QtWidgets import QApplication

    app = QApplication.instance() or QApplication([])
    prefs_path = tmp_path / "prefs.json"
    store = PreferencesStore(prefs_path)
    secrets = MemorySecretStore()
    adapter = StubAdapter()
    # Isolate catalog cache under the temp home.
    os.environ["WINDWAKE_HOME"] = str(tmp_path)
    try:
        c = AppController(preferences_store=store, secret_store=secrets, adapter=adapter, enable_hotkeys=False, start_background=False, env={})
        c.set_appearance("light")
        c.set_reduce_motion(True)
        c.set_approvals(everyday=False, serious=False)
        c.set_uses_browser_history(False)
        c.set_provider(LOCAL)
        c.select_provider_model(LOCAL, "local-test")
        c.set_session_key(LOCAL, "sk-controller-test-secret-12345")
        assert c.save_provider_key(LOCAL, "sk-controller-test-secret-12345") is True
        c.shutdown()
        raw = prefs_path.read_text()
        assert "sk-controller-test-secret-12345" not in raw
        assert "local-test" in raw
        loaded = PreferencesStore(prefs_path).load()
        assert loaded.appearance == "light" and loaded.reduce_motion is True
        assert loaded.approvals_serious is False
        assert loaded.approvals_everyday is False
        assert loaded.uses_browser_history is False
        assert loaded.provider.models[LOCAL] == "local-test"
        assert secrets.load(LOCAL) == "sk-controller-test-secret-12345"
    finally:
        os.environ.pop("WINDWAKE_HOME", None)
