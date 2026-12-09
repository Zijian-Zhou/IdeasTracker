"""Database tables.

The server never sees plaintext user content. For every account it stores:

* key material that only the client can unwrap (``wrapped_dek``),
* the *current* value of every (record_id, field) pair as opaque ciphertext,
  with its HLC timestamp and the server version at which it was last written,
* an append-only changelog (per-record history / rollback),
* encrypted attachment blobs on disk.

Accounts (app users, end-to-end encrypted) are separate from Django's own
``auth.User``, which is only used for the admin site.
"""

import secrets

from django.conf import settings
from django.db import models

ZERO_HASH = "0" * 64


class Account(models.Model):
    username = models.CharField("用户名", max_length=64, unique=True)

    # Client-side KDF inputs (public by design; needed before login).
    kdf_salt = models.CharField(max_length=64)
    kdf_params = models.JSONField()

    # argon2(auth_key) where auth_key = HKDF(Argon2id(password), "auth").
    auth_hash = models.CharField(max_length=255)
    # Data-encryption key wrapped with the password-derived key-encryption key.
    wrapped_dek = models.TextField()

    # Recovery: argon2(recovery_auth_key) + DEK wrapped with the recovery key.
    recovery_auth_hash = models.CharField(max_length=255)
    wrapped_dek_recovery = models.TextField()
    recovery_key_updated_at = models.DateTimeField("恢复密钥更新于", null=True, blank=True)

    # Sync state: last assigned version and XOR-set hash over current fields.
    version = models.BigIntegerField("同步版本", default=0)
    state_hash = models.CharField(max_length=64, default=ZERO_HASH)

    storage_bytes = models.BigIntegerField("附件占用", default=0)
    is_active = models.BooleanField("启用", default=True, help_text="停用后无法登录和同步，数据保留。")
    created_at = models.DateTimeField("注册时间", auto_now_add=True)
    last_seen_at = models.DateTimeField("最近同步", null=True, blank=True)

    class Meta:
        db_table = "accounts"
        verbose_name = "用户"
        verbose_name_plural = "用户"
        ordering = ["-created_at"]

    def __str__(self) -> str:
        return self.username


class RefreshToken(models.Model):
    account = models.ForeignKey(Account, on_delete=models.CASCADE, related_name="tokens")
    token_hash = models.CharField(max_length=64, unique=True)
    device_name = models.CharField("设备", max_length=128, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True)
    expires_at = models.DateTimeField()
    revoked = models.BooleanField(default=False)

    class Meta:
        db_table = "refresh_tokens"


class FieldValue(models.Model):
    """Current value of one field of one record (latest writer wins by HLC)."""

    account = models.ForeignKey(Account, on_delete=models.CASCADE)
    record_id = models.CharField(max_length=64)
    field = models.CharField(max_length=64)
    collection = models.CharField(max_length=32)
    value = models.TextField(null=True)  # ciphertext
    hlc = models.CharField(max_length=48)
    version = models.BigIntegerField()

    class Meta:
        db_table = "field_values"
        constraints = [
            models.UniqueConstraint(fields=["account", "record_id", "field"], name="uniq_field"),
        ]
        indexes = [models.Index(fields=["account", "version"], name="ix_field_account_version")]


class ChangeLog(models.Model):
    """Every accepted change, for history and rollback."""

    account = models.ForeignKey(Account, on_delete=models.CASCADE)
    version = models.BigIntegerField()
    record_id = models.CharField(max_length=64)
    collection = models.CharField(max_length=32)
    field = models.CharField(max_length=64)
    value = models.TextField(null=True)
    hlc = models.CharField(max_length=48)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "changelog"
        indexes = [
            models.Index(fields=["account", "record_id", "version"], name="ix_changelog_record"),
            models.Index(fields=["created_at"], name="ix_changelog_created"),
        ]


class Blob(models.Model):
    account = models.ForeignKey(Account, on_delete=models.CASCADE)
    blob_id = models.CharField(max_length=64)
    size = models.BigIntegerField()
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "blobs"
        constraints = [models.UniqueConstraint(fields=["account", "blob_id"], name="uniq_blob")]


def _new_code() -> str:
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no 0/O/1/I
    raw = "".join(secrets.choice(alphabet) for _ in range(12))
    return "-".join(raw[i : i + 4] for i in range(0, 12, 4))


class InviteCode(models.Model):
    """Single-use registration code issued by an administrator."""

    code = models.CharField("注册码", max_length=32, unique=True, default=_new_code)
    note = models.CharField("备注", max_length=200, blank=True, default="", help_text="例如发给谁。")
    created_at = models.DateTimeField("生成时间", auto_now_add=True)
    created_by = models.ForeignKey(
        settings.AUTH_USER_MODEL, verbose_name="生成人", null=True, blank=True, on_delete=models.SET_NULL
    )
    expires_at = models.DateTimeField("过期时间", null=True, blank=True, help_text="留空表示永不过期。")
    used_at = models.DateTimeField("使用时间", null=True, blank=True)
    used_by = models.ForeignKey(
        Account, verbose_name="使用者", null=True, blank=True, on_delete=models.SET_NULL, related_name="+"
    )
    used_username = models.CharField("注册用户名", max_length=64, blank=True, default="")

    class Meta:
        db_table = "invite_codes"
        verbose_name = "注册码"
        verbose_name_plural = "注册码"
        ordering = ["-created_at"]

    def __str__(self) -> str:
        return self.code

    @staticmethod
    def normalize(code: str) -> str:
        raw = "".join(c for c in code.upper() if c.isalnum())
        return "-".join(raw[i : i + 4] for i in range(0, len(raw), 4))


class SiteConfig(models.Model):
    """Singleton (pk=1) with switches the administrator controls at runtime."""

    web_enabled = models.BooleanField(
        "开启网页版", default=False, help_text="开启后，访问服务器根地址即可在浏览器中使用 IdeasTracker。"
    )
    registration_enabled = models.BooleanField(
        "开放注册", default=True, help_text="关闭后，即使持有注册码也无法注册新账号。"
    )

    class Meta:
        db_table = "site_config"
        verbose_name = "站点设置"
        verbose_name_plural = "站点设置"

    def __str__(self) -> str:
        return "站点设置"

    @classmethod
    def get(cls) -> "SiteConfig":
        obj, _ = cls.objects.get_or_create(pk=1)
        return obj
