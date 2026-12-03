import base64
import hashlib
import hmac
import secrets
import threading
import time
from collections import defaultdict, deque
from datetime import datetime, timedelta, timezone

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerifyMismatchError
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from .config import get_settings

# The client already runs a memory-hard Argon2id over the password; what reaches
# the server is a 256-bit random-looking key. A light Argon2 here is enough to
# make a leaked DB useless for logging in.
_hasher = PasswordHasher(time_cost=2, memory_cost=19 * 1024, parallelism=1)

DEFAULT_KDF_PARAMS = {"alg": "argon2id", "m": 19456, "t": 2, "p": 1, "v": 1}


def hash_key(raw: bytes) -> str:
    return _hasher.hash(raw)


def verify_key(stored: str, raw: bytes) -> bool:
    try:
        return _hasher.verify(stored, raw)
    except (VerifyMismatchError, InvalidHashError):
        return False
    except Exception:
        return False


# A valid hash of random bytes, used to keep login timing uniform for unknown users.
_DUMMY_HASH = _hasher.hash(secrets.token_bytes(32))


def verify_dummy(raw: bytes) -> None:
    verify_key(_DUMMY_HASH, raw)


def b64decode_strict(value: str, *, min_len: int = 1, max_len: int = 1 << 20) -> bytes:
    try:
        raw = base64.b64decode(value, validate=True)
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "invalid base64") from exc
    if not (min_len <= len(raw) <= max_len):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "invalid key length")
    return raw


def fake_salt(username: str) -> str:
    """Deterministic per-username salt so /prelogin does not reveal account existence."""
    key = get_settings().secret_key.encode()
    digest = hmac.new(key, b"prelogin-salt:" + username.encode(), hashlib.sha256).digest()
    return base64.b64encode(digest[:16]).decode()


# ---------------------------------------------------------------- tokens


def create_access_token(user_id: int) -> tuple[str, int]:
    s = get_settings()
    now = datetime.now(timezone.utc)
    payload = {
        "sub": str(user_id),
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(seconds=s.access_token_ttl_seconds)).timestamp()),
        "typ": "access",
    }
    return jwt.encode(payload, s.secret_key, algorithm="HS256"), s.access_token_ttl_seconds


def new_refresh_token() -> tuple[str, str]:
    token = secrets.token_urlsafe(32)
    return token, sha256_hex(token)


def sha256_hex(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


_bearer = HTTPBearer(auto_error=False)


def current_user_id(
    cred: HTTPAuthorizationCredentials | None = Depends(_bearer),
) -> int:
    if cred is None or cred.scheme.lower() != "bearer":
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "missing token")
    try:
        payload = jwt.decode(cred.credentials, get_settings().secret_key, algorithms=["HS256"])
    except jwt.ExpiredSignatureError as exc:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "token expired") from exc
    except jwt.PyJWTError as exc:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid token") from exc
    if payload.get("typ") != "access":
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid token")
    return int(payload["sub"])


# ---------------------------------------------------------------- rate limit


class FailureLimiter:
    """In-memory sliding-window counter of failed attempts per key."""

    def __init__(self) -> None:
        self._events: dict[str, deque[float]] = defaultdict(deque)
        self._lock = threading.Lock()

    def _trim(self, key: str, window: float) -> deque[float]:
        q = self._events[key]
        cutoff = time.monotonic() - window
        while q and q[0] < cutoff:
            q.popleft()
        return q

    def check(self, key: str) -> None:
        s = get_settings()
        with self._lock:
            if len(self._trim(key, s.login_window_seconds)) >= s.login_max_failures:
                raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, "too many attempts, try later")

    def fail(self, key: str) -> None:
        with self._lock:
            self._events[key].append(time.monotonic())

    def reset(self, key: str) -> None:
        with self._lock:
            self._events.pop(key, None)


login_limiter = FailureLimiter()
