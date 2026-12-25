import os
import sys
from pathlib import Path

import pytest

TESTS_DIR = Path(__file__).resolve().parent
DESKTOP = TESTS_DIR.parent
for entry in (str(DESKTOP), str(TESTS_DIR)):
    if entry not in sys.path:
        sys.path.insert(0, entry)

os.environ.setdefault("WINDWAKE_TESTING", "1")


@pytest.fixture(autouse=True)
def _clean_provider_env(monkeypatch):
    for name in (
        "OPENCODE_API_KEY",
        "OPENCODE_GO_API_KEY",
        "OPENAI_API_KEY",
        "DEEPSEEK_API_KEY",
        "WINDWAKE_CLOUD_API_KEY",
        "WINDWAKE_LOCAL_API_KEY",
    ):
        monkeypatch.delenv(name, raising=False)
