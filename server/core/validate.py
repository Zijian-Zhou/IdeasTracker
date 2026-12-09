"""Request validation (what the FastAPI version did with pydantic schemas).

Invalid input -> 422 {"detail": "..."} like before, so clients keep working.
"""

import base64
import re

from .errors import ApiError
from .security import cfg

USERNAME_RE = re.compile(r"^[A-Za-z0-9_.\-]{3,64}$")
NAME_RE = re.compile(r"^[a-z_][a-z0-9_]{0,63}$")
RECORD_ID_RE = re.compile(r"^[A-Za-z0-9\-]{8,64}$")
# HLC: 13-digit unix millis : 5-digit counter : 16-hex node id
HLC_RE = re.compile(r"^\d{13}:\d{5}:[0-9a-f]{16}$")
B64_RE = re.compile(r"^[A-Za-z0-9+/=]+$")


def invalid(msg: str) -> ApiError:
    return ApiError(422, msg)


def string(d: dict, key: str, *, pattern: re.Pattern | None = None, max_len: int = 1024, default=None) -> str:
    v = d.get(key, default)
    if not isinstance(v, str):
        raise invalid(f"{key}: required string")
    if len(v) > max_len:
        raise invalid(f"{key}: too long")
    if pattern is not None and not pattern.match(v):
        raise invalid(f"{key}: invalid format")
    return v


def username(d: dict, key: str = "username") -> str:
    return string(d, key, pattern=USERNAME_RE, max_len=64).strip().lower()


def b64_key(d: dict, key: str, *, min_len: int = 32, max_len: int = 64) -> bytes:
    """Base64 field decoding to between min_len and max_len bytes (400 if wrong length)."""
    s = string(d, key, pattern=B64_RE, max_len=128)
    try:
        raw = base64.b64decode(s, validate=True)
    except Exception as exc:  # noqa: BLE001
        raise ApiError(400, "invalid base64") from exc
    if not (min_len <= len(raw) <= max_len):
        raise ApiError(400, "invalid key length")
    return raw


def salt(d: dict) -> str:
    b64_key(d, "kdf_salt", min_len=16, max_len=32)
    return d["kdf_salt"]


def kdf_params(d: dict) -> dict:
    p = d.get("kdf_params")
    if not isinstance(p, dict):
        raise invalid("kdf_params: required")
    try:
        out = {"alg": p["alg"], "m": int(p["m"]), "t": int(p["t"]), "p": int(p["p"]), "v": int(p.get("v", 1))}
    except (KeyError, TypeError, ValueError) as exc:
        raise invalid("kdf_params: invalid") from exc
    if out["alg"] != "argon2id" or not (8 * 1024 <= out["m"] <= 1024 * 1024) or not (1 <= out["t"] <= 20) or not (
        1 <= out["p"] <= 16
    ):
        raise invalid("kdf_params: out of range")
    return out


def wrapped(d: dict, key: str) -> str:
    return string(d, key, max_len=1024)


def device_name(d: dict) -> str:
    v = d.get("device_name", "")
    return v[:128] if isinstance(v, str) else ""


def changes(d: dict) -> list[dict]:
    items = d.get("changes")
    if not isinstance(items, list):
        raise invalid("changes: required list")
    if len(items) > cfg("MAX_PUSH_CHANGES"):
        raise ApiError(413, "too many changes")
    out = []
    for c in items:
        if not isinstance(c, dict):
            raise invalid("change: object expected")
        value = c.get("value")
        if value is not None:
            if not isinstance(value, str):
                raise invalid("value: string or null")
            if len(value) > cfg("MAX_VALUE_BYTES"):
                raise invalid("value too large")
        out.append(
            {
                "record_id": string(c, "record_id", pattern=RECORD_ID_RE, max_len=64),
                "collection": string(c, "collection", pattern=NAME_RE, max_len=32),
                "field": string(c, "field", pattern=NAME_RE, max_len=64),
                "value": value,
                "hlc": string(c, "hlc", pattern=HLC_RE, max_len=48),
            }
        )
    return out


def int_param(request, key: str, default: int, lo: int, hi: int) -> int:
    raw = request.GET.get(key)
    if raw is None:
        return default
    try:
        v = int(raw)
    except ValueError as exc:
        raise invalid(f"{key}: integer expected") from exc
    if not lo <= v <= hi:
        raise invalid(f"{key}: out of range")
    return v
