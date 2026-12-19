"""Invite codes, site switches, account disabling, recovery-key rotation, web app, admin pages."""

import os
from datetime import timedelta

import pytest
from django.test import Client, override_settings
from django.utils import timezone

from core.models import Account, InviteCode, SiteConfig
from refclient import (
    AAD_DEK,
    INFO_REC_AUTH,
    INFO_REC_KEK,
    KDF_PARAMS,
    Replica,
    b64,
    derive,
    hkdf,
    open_,
    seal,
    unb64,
)


def _register_body(username: str, code) -> dict:
    body = {
        "username": username,
        "kdf_salt": b64(os.urandom(16)),
        "kdf_params": KDF_PARAMS,
        "auth_key": b64(os.urandom(32)),
        "wrapped_dek": "x",
        "recovery_auth_key": b64(os.urandom(32)),
        "wrapped_dek_recovery": "x",
    }
    if code is not None:
        body["invite_code"] = code
    return body


def test_register_requires_valid_single_use_code(client):
    r = client.post("/api/v1/auth/register", json=_register_body("nocode", None))
    assert (r.status_code, r.json()["detail"]) == (403, "invite code required")
    r = client.post("/api/v1/auth/register", json=_register_body("badcode", "AAAA-BBBB-CCCC"))
    assert (r.status_code, r.json()["detail"]) == (403, "invalid invite code")

    code = client.new_invite()
    # Codes are accepted case-insensitively and without dashes.
    r = client.post("/api/v1/auth/register", json=_register_body("first", code.replace("-", "").lower()))
    assert r.status_code == 201, r.text
    inv = InviteCode.objects.get(code=code)
    assert inv.used_username == "first" and inv.used_by.username == "first"

    r = client.post("/api/v1/auth/register", json=_register_body("second", code))
    assert (r.status_code, r.json()["detail"]) == (403, "invite code used")
    assert not Account.objects.filter(username="second").exists()


def test_expired_code_and_username_taken_keep_code_unused(client):
    expired = InviteCode.objects.create(expires_at=timezone.now() - timedelta(minutes=1))
    r = client.post("/api/v1/auth/register", json=_register_body("late", expired.code))
    assert (r.status_code, r.json()["detail"]) == (403, "invite code expired")

    Replica(client).register("taken", "pw-123456")
    code = client.new_invite()
    r = client.post("/api/v1/auth/register", json=_register_body("TAKEN", code))
    assert r.status_code == 409
    assert InviteCode.objects.get(code=code).used_at is None  # still usable


def test_registration_switch(client):
    site = SiteConfig.get()
    site.registration_enabled = False
    site.save()
    r = client.post("/api/v1/auth/register", json=_register_body("closed", client.new_invite()))
    assert (r.status_code, r.json()["detail"]) == (403, "registration disabled")
    assert client.get("/api/v1/config").json()["registration_enabled"] is False


def test_disabled_account_cannot_login_refresh_or_sync(client):
    a = Replica(client)
    a.register("mallory", "pw-123456")
    a.set("rec-00000001", "title", "x")
    a.sync()
    pre = client.get("/api/v1/auth/prelogin", params={"username": "mallory"}).json()
    keys = derive("pw-123456", unb64(pre["kdf_salt"]), pre["kdf_params"])
    tok = client.post("/api/v1/auth/login", json={"username": "mallory", "auth_key": b64(keys.auth_key)}).json()

    Account.objects.filter(username="mallory").update(is_active=False)
    assert client.get("/api/v1/sync/state", headers=a.h).status_code == 403
    assert client.post("/api/v1/auth/refresh", json={"refresh_token": tok["refresh_token"]}).status_code == 403
    assert Replica(client).login("mallory", "pw-123456").status_code == 403
    assert Replica(client).login("mallory", "wrong").status_code == 401  # no hint without the password

    Account.objects.filter(username="mallory").update(is_active=True)
    assert client.get("/api/v1/sync/state", headers=a.h).status_code == 200


def test_regenerate_recovery_key(client):
    a = Replica(client)
    old_recovery = unb64(a.register("rita", "pw-123456"))
    pre = client.get("/api/v1/auth/prelogin", params={"username": "rita"}).json()
    keys = derive("pw-123456", unb64(pre["kdf_salt"]), pre["kdf_params"])

    new_recovery = os.urandom(32)
    body = {
        "auth_key": b64(keys.auth_key),
        "recovery_auth_key": b64(hkdf(new_recovery, INFO_REC_AUTH)),
        "wrapped_dek_recovery": seal(hkdf(new_recovery, INFO_REC_KEK), a.dek, AAD_DEK),
    }
    # Needs the password as proof.
    bad = {**body, "auth_key": b64(os.urandom(32))}
    assert client.post("/api/v1/auth/recovery-key", json=bad, headers=a.h).status_code == 401
    assert client.post("/api/v1/auth/recovery-key", json=body).status_code == 401  # and a token
    r = client.post("/api/v1/auth/recovery-key", json=body, headers=a.h)
    assert r.status_code == 200, r.text

    # The new key unwraps the same DEK; the old one no longer authenticates.
    mat = client.get("/api/v1/auth/recovery-material", params={"username": "rita"}).json()
    assert open_(hkdf(new_recovery, INFO_REC_KEK), mat["wrapped_dek_recovery"], AAD_DEK) == a.dek

    def recover(rkey: bytes):
        return client.post(
            "/api/v1/auth/recover",
            json={
                "username": "rita",
                "recovery_auth_key": b64(hkdf(rkey, INFO_REC_AUTH)),
                "kdf_salt": b64(os.urandom(16)),
                "kdf_params": KDF_PARAMS,
                "auth_key": b64(os.urandom(32)),
                "wrapped_dek": "x",
            },
        )

    assert recover(old_recovery).status_code == 401
    assert recover(new_recovery).status_code == 200


def test_web_app_switch(client, settings):
    web = settings.WEB_DIR
    r = client.get("/")
    assert r.status_code == 404 and "未开启网页版" in r.text

    site = SiteConfig.get()
    site.web_enabled = True
    site.save()
    assert client.get("/").status_code == 503  # enabled, but no build deployed

    web.mkdir(parents=True)
    (web / "index.html").write_text("<html>flutter</html>", encoding="utf-8")
    (web / "main.dart.wasm").write_bytes(b"\0asm")
    r = client.get("/")
    assert r.status_code == 200 and "flutter" in r.text
    assert client.get("/some/route").text == "<html>flutter</html>"  # SPA fallback
    assert client.get("/main.dart.wasm").status_code == 200
    assert client.get("/missing.js").status_code == 404
    assert client.get("/../settings.py").status_code == 404
    # API is unaffected by the web app.
    assert client.get("/api/v1/health").json() == {"status": "ok"}


@override_settings(
    SECURE_HSTS_SECONDS=31536000,
    SECURE_HSTS_INCLUDE_SUBDOMAINS=True,
    SESSION_COOKIE_SECURE=True,
    CSRF_COOKIE_SECURE=True,
)
def test_security_headers_and_auth_cache_policy(client, settings):
    api = client.c.get("/api/v1/health", secure=True)
    assert api["Cache-Control"] == "no-store"
    assert api["X-Content-Type-Options"] == "nosniff"
    assert "max-age=31536000" in api["Strict-Transport-Security"]

    settings.WEB_DIR.mkdir(parents=True)
    (settings.WEB_DIR / "index.html").write_text("<html>flutter</html>", encoding="utf-8")
    site = SiteConfig.get()
    site.web_enabled = True
    site.save()
    web = client.c.get("/", secure=True)
    csp = web["Content-Security-Policy"]
    assert "wasm-unsafe-eval" in csp
    assert "frame-ancestors 'none'" in csp

    from django.contrib.auth.models import User

    User.objects.create_superuser("secure-admin", "", "secure-admin-pass")
    browser = Client()
    login_page = browser.get("/admin/login/", secure=True)
    assert login_page.cookies["csrftoken"]["secure"]
    response = browser.post(
        "/admin/login/",
        {"username": "secure-admin", "password": "secure-admin-pass"},
        secure=True,
    )
    assert response.cookies["sessionid"]["secure"]


@pytest.fixture()
def admin_client(db):
    from django.contrib.auth.models import User

    User.objects.create_superuser("root", "", "root-pass-123")
    c = Client()
    c.login(username="root", password="root-pass-123")
    return c


def test_admin_pages_and_invite_generation(client, admin_client):
    Replica(client).register("someone", "pw-123456")
    for url in (
        "/admin/",
        "/admin/core/account/",
        f"/admin/core/account/{Account.objects.get(username='someone').pk}/change/",
        "/admin/core/invitecode/",
        "/admin/core/invitecode/generate/",
    ):
        assert admin_client.get(url).status_code == 200, url
    assert admin_client.get("/admin/core/siteconfig/").status_code == 302

    before = InviteCode.objects.count()
    r = admin_client.post("/admin/core/invitecode/generate/", {"count": 3, "note": "实验室", "valid_days": 7})
    assert r.status_code == 200
    new = InviteCode.objects.order_by("-id")[:3]
    assert InviteCode.objects.count() == before + 3
    assert all(c.code in r.content.decode() and c.note == "实验室" and c.expires_at for c in new)

    # Deleting a user from the admin removes their data and files.
    acc = Account.objects.get(username="someone")
    r = admin_client.post(f"/admin/core/account/{acc.pk}/delete/", {"post": "yes"})
    assert r.status_code == 302
    assert not Account.objects.filter(username="someone").exists()


def test_admin_requires_login(client):
    assert client.get("/admin/").status_code == 302
