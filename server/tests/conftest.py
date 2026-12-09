import json as _json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))


class Resp:
    """httpx-like view of a Django test response."""

    def __init__(self, r) -> None:
        self.status_code = r.status_code
        self.content = b"".join(r.streaming_content) if r.streaming else r.content
        self.headers = r

    @property
    def text(self) -> str:
        return self.content.decode(errors="replace")

    def json(self):
        return _json.loads(self.content)


class ApiClient:
    """Wraps django.test.Client with the httpx-style calls the tests (and refclient) use."""

    def __init__(self, c) -> None:
        self.c = c

    def get(self, url, params=None, headers=None):
        return Resp(self.c.get(url, data=params or {}, headers=headers or {}))

    def post(self, url, json=None, headers=None):
        return Resp(
            self.c.post(url, data=_json.dumps(json or {}), content_type="application/json", headers=headers or {})
        )

    def put(self, url, content=b"", headers=None):
        return Resp(self.c.put(url, data=content, content_type="application/octet-stream", headers=headers or {}))

    def delete(self, url, headers=None):
        return Resp(self.c.delete(url, headers=headers or {}))

    def new_invite(self) -> str:
        from core.models import InviteCode

        return InviteCode.objects.create(note="test").code


@pytest.fixture(autouse=True)
def _isolated(settings, tmp_path):
    from django.core.cache import cache

    settings.DATA_DIR = tmp_path
    settings.WEB_DIR = tmp_path / "webapp"
    settings.IT = {**settings.IT, "MAX_BLOB_BYTES": 1024 * 1024}
    cache.clear()


@pytest.fixture()
def client(db):
    from django.test import Client

    return ApiClient(Client())
