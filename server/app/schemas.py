from pydantic import BaseModel, Field, field_validator

USERNAME_RE = r"^[A-Za-z0-9_.\-]{3,64}$"
NAME_RE = r"^[a-z_][a-z0-9_]{0,63}$"
RECORD_ID_RE = r"^[A-Za-z0-9\-]{8,64}$"
# HLC: 13-digit unix millis : 5-digit counter : 16-hex node id
HLC_RE = r"^\d{13}:\d{5}:[0-9a-f]{16}$"
B64 = r"^[A-Za-z0-9+/=]+$"


class KdfParams(BaseModel):
    alg: str = Field(pattern=r"^argon2id$")
    m: int = Field(ge=8 * 1024, le=1024 * 1024)
    t: int = Field(ge=1, le=20)
    p: int = Field(ge=1, le=16)
    v: int = 1


class RegisterIn(BaseModel):
    username: str = Field(pattern=USERNAME_RE)
    kdf_salt: str = Field(pattern=B64, max_length=64)
    kdf_params: KdfParams
    auth_key: str = Field(pattern=B64, max_length=128)
    wrapped_dek: str = Field(max_length=1024)
    recovery_auth_key: str = Field(pattern=B64, max_length=128)
    wrapped_dek_recovery: str = Field(max_length=1024)


class PreloginOut(BaseModel):
    kdf_salt: str
    kdf_params: KdfParams


class LoginIn(BaseModel):
    username: str = Field(pattern=USERNAME_RE)
    auth_key: str = Field(pattern=B64, max_length=128)
    device_name: str = Field(default="", max_length=128)


class TokenOut(BaseModel):
    access_token: str
    refresh_token: str
    expires_in: int
    user_id: int
    username: str
    wrapped_dek: str


class RefreshIn(BaseModel):
    refresh_token: str = Field(max_length=256)


class ChangePasswordIn(BaseModel):
    old_auth_key: str = Field(pattern=B64, max_length=128)
    kdf_salt: str = Field(pattern=B64, max_length=64)
    kdf_params: KdfParams
    auth_key: str = Field(pattern=B64, max_length=128)
    wrapped_dek: str = Field(max_length=1024)
    device_name: str = Field(default="", max_length=128)


class RecoverIn(BaseModel):
    username: str = Field(pattern=USERNAME_RE)
    recovery_auth_key: str = Field(pattern=B64, max_length=128)
    kdf_salt: str = Field(pattern=B64, max_length=64)
    kdf_params: KdfParams
    auth_key: str = Field(pattern=B64, max_length=128)
    wrapped_dek: str = Field(max_length=1024)
    device_name: str = Field(default="", max_length=128)


class RecoveryMaterialOut(BaseModel):
    wrapped_dek_recovery: str


class DeleteAccountIn(BaseModel):
    auth_key: str = Field(pattern=B64, max_length=128)


# ---------------------------------------------------------------- sync


class Change(BaseModel):
    record_id: str = Field(pattern=RECORD_ID_RE)
    collection: str = Field(pattern=NAME_RE, max_length=32)
    field: str = Field(pattern=NAME_RE)
    value: str | None = None  # ciphertext ("v1.<base64>") or null
    hlc: str = Field(pattern=HLC_RE)

    @field_validator("value")
    @classmethod
    def _value_size(cls, v: str | None) -> str | None:
        from .config import get_settings

        if v is not None and len(v) > get_settings().max_value_bytes:
            raise ValueError("value too large")
        return v


class ServerChange(Change):
    version: int


class PushIn(BaseModel):
    changes: list[Change]


class Rejected(BaseModel):
    record_id: str
    field: str
    reason: str  # "stale" | "clock_skew"


class PushOut(BaseModel):
    accepted: int
    rejected: list[Rejected]
    version: int
    state_hash: str


class StateOut(BaseModel):
    version: int
    state_hash: str


class PullOut(BaseModel):
    changes: list[ServerChange]
    has_more: bool
    # Highest version included in ``changes`` (or ``since`` if none) — the
    # client's next ``since`` cursor.
    cursor: int
    version: int
    state_hash: str


class HistoryOut(BaseModel):
    entries: list[ServerChange]
