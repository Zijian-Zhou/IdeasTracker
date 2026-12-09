import base64
import hashlib
import hmac
import secrets
from datetime import timedelta

import jwt
from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerifyMismatchError
from django.conf import settings
from django.core.cache import cache
from django.utils import timezone

from .errors import ApiError
from .models import Account

# The client already runs a memory-hard Argon2id over the password; what reaches
# the server is a 256-bit random-looking key. A light Argon2 here is enough to
# make a leaked DB useless for logging in.
_hasher = PasswordHasher(time_cost=2, memory_cost=19 * 1024, parallelism=1)

DEFAULT_KDF_PARAMS = {"alg": "argon2id", "m": 19456, "t": 2, "p": 1, "v": 1}


def cfg(name: str) -> int:
    return settings.IT[name]


def hash_key(raw: bytes) -> str:
    return _hasher.hash(raw)


def verify_key(stored: str, raw: bytes) -> bool:
    try:
        return _hasher.verify(stored, raw)
    except (VerifyMismatchError, InvalidHashError):
        return False
    except Exception:  # noqa: BLE001
        return False


# A valid hash of random bytes, used to keep login timing uniform for unknown users.
_DUMMY_HASH = _hasher.hash(secrets.token_bytes(32))


def verify_dummy(raw: bytes) -> None:
    verify_key(_DUMMY_HASH, raw)


def fake_salt(username: str) -> str:
    """Deterministic per-username salt so /prelogin does not reveal account existence."""
    digest = hmac.new(settings.SECRET_KEY.encode(), b"prelogin-salt:" + username.encode(), hashlib.sha256).digest()
    return base64.b64encode(digest[:16]).decode()


def sha256_hex(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


# ---------------------------------------------------------------- tokens


def create_access_token(account_id: int) -> tuple[str, int]:
    ttl = cfg("ACCESS_TOKEN_TTL_SECONDS")
    now = timezone.now()
    payload = {
        "sub": str(account_id),
        "iat": int(now.timestamp()),
        "exp": int((now + timedelta(seconds=ttl)).timestamp()),
        "typ": "access",
    }
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256"), ttl


def new_refresh_token() -> tuple[str, str]:
    token = secrets.token_urlsafe(32)
    return token, sha256_hex(token)


def authenticate(request) -> Account:
    """Account of the bearer access token; 401 if missing/invalid/disabled."""
    header = request.headers.get("Authorization", "")
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise ApiError(401, "missing token")
    try:
        payload = jwt.decode(token, settings.SECRET_KEY, algorithms=["HS256"])
    except jwt.ExpiredSignatureError as exc:
        raise ApiError(401, "token expired") from exc
    except jwt.PyJWTError as exc:
        raise ApiError(401, "invalid token") from exc
    if payload.get("typ") != "access":
        raise ApiError(401, "invalid token")
    account = Account.objects.filter(pk=int(payload["sub"])).first()
    if account is None:
        raise ApiError(401, "unknown user")
    if not account.is_active:
        raise ApiError(403, "account disabled")
    return account


# ---------------------------------------------------------------- rate limit


class FailureLimiter:
    """Counts failed attempts per key in the Django cache (fixed window)."""

    def _key(self, key: str) -> str:
        return f"it-fail:{key}"

    def check(self, key: str) -> None:
        if (cache.get(self._key(key)) or 0) >= cfg("LOGIN_MAX_FAILURES"):
            raise ApiError(429, "too many attempts, try later")

    def fail(self, key: str) -> None:
        k = self._key(key)
        if cache.add(k, 1, timeout=cfg("LOGIN_WINDOW_SECONDS")):
            return
        try:
            cache.incr(k)
        except ValueError:
            cache.set(k, 1, timeout=cfg("LOGIN_WINDOW_SECONDS"))

    def reset(self, key: str) -> None:
        cache.delete(self._key(key))


login_limiter = FailureLimiter()
