"""Reference client implementing the IdeasTracker crypto + sync protocol.

This is the executable specification the Flutter client mirrors
(see docs/PROTOCOL.md). It is used by the tests.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import time
from dataclasses import dataclass, field

from argon2.low_level import Type, hash_secret_raw
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

INFO_AUTH = b"ideas-tracker/auth"
INFO_KEK = b"ideas-tracker/kek"
INFO_REC_AUTH = b"ideas-tracker/recovery-auth"
INFO_REC_KEK = b"ideas-tracker/recovery-kek"
AAD_DEK = b"ideas-tracker/dek"

KDF_PARAMS = {"alg": "argon2id", "m": 19456, "t": 2, "p": 1, "v": 1}


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def unb64(s: str) -> bytes:
    return base64.b64decode(s)


def hkdf(key: bytes, info: bytes) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=info).derive(key)


def argon2id(password: str, salt: bytes, params: dict) -> bytes:
    return hash_secret_raw(
        password.encode("utf-8"),
        salt,
        time_cost=params["t"],
        memory_cost=params["m"],
        parallelism=params["p"],
        hash_len=32,
        type=Type.ID,
    )


def seal(key: bytes, plaintext: bytes, aad: bytes) -> str:
    nonce = os.urandom(12)
    return "v1." + b64(nonce + AESGCM(key).encrypt(nonce, plaintext, aad))


def open_(key: bytes, token: str, aad: bytes) -> bytes:
    assert token.startswith("v1.")
    raw = unb64(token[3:])
    return AESGCM(key).decrypt(raw[:12], raw[12:], aad)


def field_aad(record_id: str, field_name: str) -> bytes:
    return f"{record_id}\x1f{field_name}".encode()


def hash_element(record_id: str, field_name: str, hlc: str) -> int:
    return int.from_bytes(
        hashlib.sha256(f"{record_id}\x1f{field_name}\x1f{hlc}".encode()).digest(), "big"
    )


@dataclass
class Keys:
    auth_key: bytes
    kek: bytes


def derive(password: str, salt: bytes, params: dict) -> Keys:
    master = argon2id(password, salt, params)
    return Keys(hkdf(master, INFO_AUTH), hkdf(master, INFO_KEK))


class HLC:
    def __init__(self, node: str) -> None:
        self.node = node
        self.ms = 0
        self.counter = 0

    def now(self) -> str:
        wall = int(time.time() * 1000)
        if wall > self.ms:
            self.ms, self.counter = wall, 0
        else:
            self.counter += 1
        return f"{self.ms:013d}:{self.counter:05d}:{self.node}"

    def observe(self, hlc: str) -> None:
        ms, c = int(hlc[:13]), int(hlc[14:19])
        if ms > self.ms or (ms == self.ms and c > self.counter):
            self.ms, self.counter = ms, c


@dataclass
class Replica:
    """A device: local field store, pending queue, sync cursor, local hash."""

    http: object  # httpx-like client (see conftest.ApiClient)
    node: str = field(default_factory=lambda: os.urandom(8).hex())
    token: str = ""
    dek: bytes = b""
    fields: dict = field(default_factory=dict)  # (rid, field) -> (collection, value, hlc)
    pending: set = field(default_factory=set)
    cursor: int = 0
    hash: int = 0
    pushed_values: int = 0

    def __post_init__(self) -> None:
        self.clock = HLC(self.node)

    # -------------------------------------------------- auth
    def register(self, username: str, password: str, invite_code: str | None = None) -> str:
        if invite_code is None:
            invite_code = self.http.new_invite()  # test helper: admin issues a code
        salt = os.urandom(16)
        keys = derive(password, salt, KDF_PARAMS)
        self.dek = os.urandom(32)
        recovery_key = os.urandom(32)
        r = self.http.post(
            "/api/v1/auth/register",
            json={
                "username": username,
                "invite_code": invite_code,
                "kdf_salt": b64(salt),
                "kdf_params": KDF_PARAMS,
                "auth_key": b64(keys.auth_key),
                "wrapped_dek": seal(keys.kek, self.dek, AAD_DEK),
                "recovery_auth_key": b64(hkdf(recovery_key, INFO_REC_AUTH)),
                "wrapped_dek_recovery": seal(hkdf(recovery_key, INFO_REC_KEK), self.dek, AAD_DEK),
            },
        )
        assert r.status_code == 201, r.text
        self.token = r.json()["access_token"]
        self.username = username
        return b64(recovery_key)

    def login(self, username: str, password: str) -> object:
        pre = self.http.get("/api/v1/auth/prelogin", params={"username": username}).json()
        keys = derive(password, unb64(pre["kdf_salt"]), pre["kdf_params"])
        r = self.http.post(
            "/api/v1/auth/login",
            json={"username": username, "auth_key": b64(keys.auth_key), "device_name": "test"},
        )
        if r.status_code == 200:
            self.token = r.json()["access_token"]
            self.dek = open_(keys.kek, r.json()["wrapped_dek"], AAD_DEK)
        return r

    @property
    def h(self) -> dict:
        return {"Authorization": f"Bearer {self.token}"}

    # -------------------------------------------------- local edits
    def set(self, rid: str, fname: str, value, collection: str = "item") -> None:
        hlc = self.clock.now()
        self._apply(rid, fname, collection, value, hlc)
        self.pending.add((rid, fname))

    def get(self, rid: str, fname: str):
        v = self.fields.get((rid, fname))
        return None if v is None else v[1]

    def _apply(self, rid, fname, collection, value, hlc) -> None:
        old = self.fields.get((rid, fname))
        if old is not None:
            self.hash ^= hash_element(rid, fname, old[2])
        self.hash ^= hash_element(rid, fname, hlc)
        self.fields[(rid, fname)] = (collection, value, hlc)

    # -------------------------------------------------- sync
    def sync(self) -> dict:
        stats = {"pushed": 0, "pulled": 0, "skipped": False, "full": False}
        if self.pending:
            changes = []
            for rid, fname in sorted(self.pending):
                col, val, hlc = self.fields[(rid, fname)]
                enc = None if val is None else seal(
                    self.dek, json.dumps(val).encode(), field_aad(rid, fname)
                )
                changes.append(
                    {"record_id": rid, "collection": col, "field": fname, "value": enc, "hlc": hlc}
                )
            r = self.http.post("/api/v1/sync/push", json={"changes": changes}, headers=self.h)
            assert r.status_code == 200, r.text
            stats["pushed"] = len(changes)
            self.pending.clear()

        st = self.http.get("/api/v1/sync/state", headers=self.h).json()
        if st["version"] == self.cursor and int(st["state_hash"], 16) == self.hash:
            stats["skipped"] = True
            return stats

        stats["pulled"] = self._pull(self.cursor)
        st = self.http.get("/api/v1/sync/state", headers=self.h).json()
        if int(st["state_hash"], 16) != self.hash:
            # Divergence (e.g. lost local data): rebuild from scratch.
            self.fields.clear()
            self.hash = 0
            stats["full"] = True
            stats["pulled"] = self._pull(0)
        return stats

    def _pull(self, since: int) -> int:
        n = 0
        while True:
            r = self.http.get(
                "/api/v1/sync/changes", params={"since": since, "limit": 50}, headers=self.h
            ).json()
            for c in r["changes"]:
                n += 1
                self.clock.observe(c["hlc"])
                local = self.fields.get((c["record_id"], c["field"]))
                if local is not None and local[2] >= c["hlc"]:
                    continue
                val = None
                if c["value"] is not None:
                    val = json.loads(
                        open_(self.dek, c["value"], field_aad(c["record_id"], c["field"]))
                    )
                self._apply(c["record_id"], c["field"], c["collection"], val, c["hlc"])
                self.pending.discard((c["record_id"], c["field"]))
            since = r["cursor"]
            self.cursor = since
            if not r["has_more"]:
                return n
