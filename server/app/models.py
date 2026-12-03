"""Database tables.

The server never sees plaintext user content. For every user it stores:

* account + key material that only the client can unwrap (``wrapped_dek``),
* the *current* value of every (record_id, field) pair as opaque ciphertext,
  together with its HLC timestamp and the monotonically increasing server
  version at which it was last written,
* an append-only changelog (used for per-record history / rollback),
* encrypted attachment blobs on disk.
"""

from datetime import datetime, timezone

from sqlalchemy import (
    BigInteger,
    Boolean,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    JSON,
    String,
    Text,
)
from sqlalchemy.orm import Mapped, mapped_column

from .db import Base


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class User(Base):
    __tablename__ = "users"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    username: Mapped[str] = mapped_column(String(64), unique=True, index=True)

    # Client-side KDF inputs (public by design; needed before login).
    kdf_salt: Mapped[str] = mapped_column(String(64))
    kdf_params: Mapped[dict] = mapped_column(JSON)

    # argon2(auth_key) where auth_key = HKDF(Argon2id(password), "auth").
    auth_hash: Mapped[str] = mapped_column(String(255))
    # Data-encryption key wrapped with the password-derived key-encryption key.
    wrapped_dek: Mapped[str] = mapped_column(Text)

    # Recovery: argon2(recovery_auth_key) + DEK wrapped with the recovery key.
    recovery_auth_hash: Mapped[str] = mapped_column(String(255))
    wrapped_dek_recovery: Mapped[str] = mapped_column(Text)

    # Sync state: last assigned version and XOR-set hash over current fields.
    version: Mapped[int] = mapped_column(BigInteger, default=0)
    state_hash: Mapped[str] = mapped_column(String(64), default="0" * 64)

    storage_bytes: Mapped[int] = mapped_column(BigInteger, default=0)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class RefreshToken(Base):
    __tablename__ = "refresh_tokens"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    token_hash: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    device_name: Mapped[str] = mapped_column(String(128), default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked: Mapped[bool] = mapped_column(Boolean, default=False)


class FieldValue(Base):
    """Current value of one field of one record (latest-writer-wins by HLC)."""

    __tablename__ = "field_values"

    user_id: Mapped[int] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    record_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    field: Mapped[str] = mapped_column(String(64), primary_key=True)
    collection: Mapped[str] = mapped_column(String(32))
    value: Mapped[str | None] = mapped_column(Text, nullable=True)  # ciphertext
    hlc: Mapped[str] = mapped_column(String(48))
    version: Mapped[int] = mapped_column(BigInteger)

    __table_args__ = (Index("ix_field_values_user_version", "user_id", "version"),)


class ChangeLog(Base):
    """Every accepted change, for history and rollback."""

    __tablename__ = "changelog"

    id: Mapped[int] = mapped_column(BigInteger().with_variant(Integer, "sqlite"), primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(BigInteger)
    record_id: Mapped[str] = mapped_column(String(64))
    collection: Mapped[str] = mapped_column(String(32))
    field: Mapped[str] = mapped_column(String(64))
    value: Mapped[str | None] = mapped_column(Text, nullable=True)
    hlc: Mapped[str] = mapped_column(String(48))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    __table_args__ = (
        Index("ix_changelog_user_record", "user_id", "record_id", "version"),
        Index("ix_changelog_created", "created_at"),
    )


class Blob(Base):
    __tablename__ = "blobs"

    user_id: Mapped[int] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    blob_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    size: Mapped[int] = mapped_column(BigInteger)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
