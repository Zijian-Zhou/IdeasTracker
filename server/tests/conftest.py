import os
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("IT_DATABASE_URL", f"sqlite:///{(tmp_path / 'test.db').as_posix()}")
    monkeypatch.setenv("IT_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("IT_SECRET_KEY", "test-secret-" + "x" * 40)
    monkeypatch.setenv("IT_MAX_BLOB_BYTES", str(1024 * 1024))

    from app import config, db
    from app.security import login_limiter

    config.get_settings.cache_clear()
    db._engine = None
    db._SessionLocal = None
    login_limiter._events.clear()

    from fastapi.testclient import TestClient

    from app.main import app

    with TestClient(app) as c:
        yield c
    if db._engine is not None:
        db._engine.dispose()
