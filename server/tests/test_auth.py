import hashlib
import os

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


def test_register_login_unwraps_same_dek(client):
    a = Replica(client)
    a.register("alice", "correct horse")
    b = Replica(client)
    r = b.login("alice", "correct horse")
    assert r.status_code == 200
    assert b.dek == a.dek


def test_wrong_password_rejected(client):
    Replica(client).register("bob", "pw-123456")
    r = Replica(client).login("bob", "nope")
    assert r.status_code == 401


def test_server_never_stores_plain_auth_key_or_dek(client):
    a = Replica(client)
    a.register("carol", "pw-123456")
    from core.models import Account

    u = Account.objects.get(username="carol")
    assert u.auth_hash.startswith("$argon2")
    assert b64(a.dek) not in u.wrapped_dek


def test_prelogin_does_not_leak_existence(client):
    r1 = client.get("/api/v1/auth/prelogin", params={"username": "ghost"}).json()
    r2 = client.get("/api/v1/auth/prelogin", params={"username": "ghost"}).json()
    assert r1 == r2  # deterministic fake salt
    assert len(unb64(r1["kdf_salt"])) == 16


def test_duplicate_username(client):
    Replica(client).register("dave", "pw-123456")
    r = client.post(
        "/api/v1/auth/register",
        json={
            "username": "DAVE",
            "invite_code": client.new_invite(),
            "kdf_salt": b64(os.urandom(16)),
            "kdf_params": KDF_PARAMS,
            "auth_key": b64(os.urandom(32)),
            "wrapped_dek": "x",
            "recovery_auth_key": b64(os.urandom(32)),
            "wrapped_dek_recovery": "x",
        },
    )
    assert r.status_code == 409


def test_refresh_rotation_and_reuse_detection(client):
    a = Replica(client)
    a.register("erin", "pw-123456")
    pre = client.get("/api/v1/auth/prelogin", params={"username": "erin"}).json()
    keys = derive("pw-123456", unb64(pre["kdf_salt"]), pre["kdf_params"])
    tok = client.post(
        "/api/v1/auth/login", json={"username": "erin", "auth_key": b64(keys.auth_key)}
    ).json()
    r1 = client.post("/api/v1/auth/refresh", json={"refresh_token": tok["refresh_token"]})
    assert r1.status_code == 200
    # Reusing the old token is refused and burns the new one too.
    assert client.post("/api/v1/auth/refresh", json={"refresh_token": tok["refresh_token"]}).status_code == 401
    assert client.post("/api/v1/auth/refresh", json={"refresh_token": r1.json()["refresh_token"]}).status_code == 401


def test_change_password_keeps_data_key(client):
    a = Replica(client)
    a.register("frank", "old-password")
    a.set("rec-00000001", "title", "hello")
    a.sync()

    pre = client.get("/api/v1/auth/prelogin", params={"username": "frank"}).json()
    old = derive("old-password", unb64(pre["kdf_salt"]), pre["kdf_params"])
    salt = os.urandom(16)
    new = derive("new-password", salt, KDF_PARAMS)
    r = client.post(
        "/api/v1/auth/change-password",
        headers=a.h,
        json={
            "old_auth_key": b64(old.auth_key),
            "kdf_salt": b64(salt),
            "kdf_params": KDF_PARAMS,
            "auth_key": b64(new.auth_key),
            "wrapped_dek": seal(new.kek, a.dek, AAD_DEK),
        },
    )
    assert r.status_code == 200, r.text
    assert Replica(client).login("frank", "old-password").status_code == 401
    b = Replica(client)
    assert b.login("frank", "new-password").status_code == 200
    b.sync()
    assert b.get("rec-00000001", "title") == "hello"


def test_recovery_key_resets_password(client):
    a = Replica(client)
    rk = unb64(a.register("gina", "forgotten"))
    a.set("rec-00000001", "title", "secret idea")
    a.sync()

    mat = client.get("/api/v1/auth/recovery-material", params={"username": "gina"}).json()
    dek = open_(hkdf(rk, INFO_REC_KEK), mat["wrapped_dek_recovery"], AAD_DEK)
    salt = os.urandom(16)
    new = derive("brand-new", salt, KDF_PARAMS)
    r = client.post(
        "/api/v1/auth/recover",
        json={
            "username": "gina",
            "recovery_auth_key": b64(hkdf(rk, INFO_REC_AUTH)),
            "kdf_salt": b64(salt),
            "kdf_params": KDF_PARAMS,
            "auth_key": b64(new.auth_key),
            "wrapped_dek": seal(new.kek, dek, AAD_DEK),
        },
    )
    assert r.status_code == 200, r.text
    b = Replica(client)
    assert b.login("gina", "brand-new").status_code == 200
    b.sync()
    assert b.get("rec-00000001", "title") == "secret idea"


def test_login_rate_limit(client):
    Replica(client).register("henry", "pw-123456")
    for _ in range(10):
        assert Replica(client).login("henry", "bad").status_code == 401
    assert Replica(client).login("henry", "pw-123456").status_code == 429


def test_requires_token(client):
    assert client.get("/api/v1/sync/state").status_code == 401
    assert client.get("/api/v1/sync/state", headers={"Authorization": "Bearer junk"}).status_code == 401
    assert client.post("/api/v1/sync/push", json={"changes": []}).status_code == 401
    assert client.get("/api/v1/sync/changes").status_code == 401
    assert client.get("/api/v1/sync/records/rec-00000001/history").status_code == 401
    blob = "/api/v1/blobs/" + "a" * 32
    assert client.get(blob).status_code == 401
    assert client.put(blob, content=b"ciphertext").status_code == 401
    assert client.delete(blob).status_code == 401


def test_refresh_tokens_are_stored_as_hashes(client):
    Replica(client).register("tokenuser", "pw-123456")
    from core.models import RefreshToken

    pre = client.get("/api/v1/auth/prelogin", params={"username": "tokenuser"}).json()
    keys = derive("pw-123456", unb64(pre["kdf_salt"]), pre["kdf_params"])
    response = client.post(
        "/api/v1/auth/login",
        json={"username": "tokenuser", "auth_key": b64(keys.auth_key)},
    )
    refresh = response.json()["refresh_token"]
    row = RefreshToken.objects.filter(account__username="tokenuser").order_by("-id").first()
    assert row is not None
    assert len(row.token_hash) == 64
    assert row.token_hash == hashlib.sha256(refresh.encode()).hexdigest()
    assert refresh not in row.token_hash


def test_delete_account(client):
    a = Replica(client)
    a.register("ivan", "pw-123456")
    pre = client.get("/api/v1/auth/prelogin", params={"username": "ivan"}).json()
    keys = derive("pw-123456", unb64(pre["kdf_salt"]), pre["kdf_params"])
    r = client.post("/api/v1/auth/delete-account", headers=a.h, json={"auth_key": b64(keys.auth_key)})
    assert r.status_code == 204
    assert Replica(client).login("ivan", "pw-123456").status_code == 401
