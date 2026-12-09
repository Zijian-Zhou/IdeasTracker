import base64
import hashlib
import shutil
from datetime import timedelta

from django.conf import settings
from django.db import IntegrityError, transaction
from django.utils import timezone

from . import validate as v
from .errors import ApiError, api, json_body
from .models import Account, Blob, ChangeLog, FieldValue, InviteCode, RefreshToken, SiteConfig
from .security import (
    DEFAULT_KDF_PARAMS,
    authenticate,
    cfg,
    create_access_token,
    fake_salt,
    hash_key,
    login_limiter,
    new_refresh_token,
    sha256_hex,
    verify_dummy,
    verify_key,
)


def _client_ip(request) -> str:
    fwd = request.headers.get("X-Forwarded-For", "")
    return fwd.split(",")[0].strip() if fwd else request.META.get("REMOTE_ADDR", "?")


def _issue_tokens(account: Account, device_name: str) -> dict:
    access, ttl = create_access_token(account.id)
    refresh, refresh_hash = new_refresh_token()
    RefreshToken.objects.create(
        account=account,
        token_hash=refresh_hash,
        device_name=device_name[:128],
        expires_at=timezone.now() + timedelta(days=cfg("REFRESH_TOKEN_TTL_DAYS")),
    )
    return {
        "access_token": access,
        "refresh_token": refresh,
        "expires_in": ttl,
        "user_id": account.id,
        "username": account.username,
        "wrapped_dek": account.wrapped_dek,
    }


def _revoke_all(account: Account) -> None:
    RefreshToken.objects.filter(account=account).update(revoked=True)


@api(("GET",))
def config(request):
    """Public switches a client may show (e.g. hide "register" when closed)."""
    site = SiteConfig.get()
    return {"registration_enabled": site.registration_enabled, "invite_required": True, "web_enabled": site.web_enabled}


@api(("POST",))
def register(request):
    if not SiteConfig.get().registration_enabled:
        raise ApiError(403, "registration disabled")
    d = json_body(request)
    username = v.username(d)
    code_raw = d.get("invite_code")
    if not isinstance(code_raw, str) or not code_raw.strip():
        raise ApiError(403, "invite code required")
    kdf_salt, params = v.salt(d), v.kdf_params(d)
    auth_key = v.b64_key(d, "auth_key")
    recovery_key = v.b64_key(d, "recovery_auth_key")
    wrapped_dek, wrapped_rec = v.wrapped(d, "wrapped_dek"), v.wrapped(d, "wrapped_dek_recovery")

    ip = _client_ip(request)
    login_limiter.check(f"inv:{ip}")
    with transaction.atomic():
        invite = InviteCode.objects.select_for_update().filter(code=InviteCode.normalize(code_raw)).first()
        if invite is None:
            login_limiter.fail(f"inv:{ip}")  # slows down guessing
            raise ApiError(403, "invalid invite code")
        if invite.used_at is not None:
            raise ApiError(403, "invite code used")
        if invite.expires_at is not None and invite.expires_at < timezone.now():
            raise ApiError(403, "invite code expired")
        if Account.objects.filter(username=username).exists():
            raise ApiError(409, "username taken")
        try:
            account = Account.objects.create(
                username=username,
                kdf_salt=kdf_salt,
                kdf_params=params,
                auth_hash=hash_key(auth_key),
                wrapped_dek=wrapped_dek,
                recovery_auth_hash=hash_key(recovery_key),
                wrapped_dek_recovery=wrapped_rec,
                recovery_key_updated_at=timezone.now(),
            )
        except IntegrityError as exc:
            raise ApiError(409, "username taken") from exc
        invite.used_at = timezone.now()
        invite.used_by = account
        invite.used_username = username
        invite.save(update_fields=["used_at", "used_by", "used_username"])
        return _issue_tokens(account, v.device_name(d)), 201


@api(("GET",))
def prelogin(request):
    username = v.username(request.GET)
    account = Account.objects.filter(username=username).first()
    if account is None:
        return {"kdf_salt": fake_salt(username), "kdf_params": DEFAULT_KDF_PARAMS}
    return {"kdf_salt": account.kdf_salt, "kdf_params": account.kdf_params}


@api(("POST",))
def login(request):
    d = json_body(request)
    username = v.username(d)
    keys = (f"u:{username}", f"ip:{_client_ip(request)}")
    for k in keys:
        login_limiter.check(k)
    auth_key = v.b64_key(d, "auth_key")
    account = Account.objects.filter(username=username).first()
    if account is None:
        verify_dummy(auth_key)
        ok = False
    else:
        ok = verify_key(account.auth_hash, auth_key)
    if not ok or account is None:
        for k in keys:
            login_limiter.fail(k)
        raise ApiError(401, "invalid username or password")
    login_limiter.reset(f"u:{username}")
    if not account.is_active:
        raise ApiError(403, "account disabled")
    return _issue_tokens(account, v.device_name(d))


@api(("POST",))
def refresh(request):
    d = json_body(request)
    token = v.string(d, "refresh_token", max_len=256)
    reused_by = None
    with transaction.atomic():
        row = RefreshToken.objects.select_for_update().filter(token_hash=sha256_hex(token)).first()
        if row is None:
            raise ApiError(401, "invalid refresh token")
        if row.revoked:
            # Reuse of a rotated token: assume theft, revoke the whole family
            # (below, outside this transaction, which the error rolls back).
            reused_by = row.account_id
        elif row.expires_at < timezone.now():
            raise ApiError(401, "refresh token expired")
        account = row.account
        if not account.is_active:
            raise ApiError(403, "account disabled")
        if reused_by is None:
            row.revoked = True  # rotate
            row.save(update_fields=["revoked"])
            return _issue_tokens(account, row.device_name)
    RefreshToken.objects.filter(account_id=reused_by).update(revoked=True)
    raise ApiError(401, "invalid refresh token")


@api(("POST",))
def logout(request):
    d = json_body(request)
    token = v.string(d, "refresh_token", max_len=256)
    RefreshToken.objects.filter(token_hash=sha256_hex(token)).update(revoked=True)


def _check_password(account: Account, d: dict, key: str, limiter_key: str) -> None:
    login_limiter.check(limiter_key)
    if not verify_key(account.auth_hash, v.b64_key(d, key)):
        login_limiter.fail(limiter_key)
        raise ApiError(401, "wrong password")


@api(("POST",))
def change_password(request):
    account = authenticate(request)
    d = json_body(request)
    _check_password(account, d, "old_auth_key", f"cp:{account.id}")
    account.kdf_salt = v.salt(d)
    account.kdf_params = v.kdf_params(d)
    account.auth_hash = hash_key(v.b64_key(d, "auth_key"))
    account.wrapped_dek = v.wrapped(d, "wrapped_dek")
    with transaction.atomic():
        account.save()
        _revoke_all(account)
        return _issue_tokens(account, v.device_name(d))


@api(("POST",))
def recovery_key(request):
    """Replaces the recovery key. Requires the password (auth_key) as proof.

    The client generates a fresh random recovery key, wraps the DEK it holds
    with it and shows the key once. The old recovery key stops working.
    """
    account = authenticate(request)
    d = json_body(request)
    _check_password(account, d, "auth_key", f"rk:{account.id}")
    account.recovery_auth_hash = hash_key(v.b64_key(d, "recovery_auth_key"))
    account.wrapped_dek_recovery = v.wrapped(d, "wrapped_dek_recovery")
    account.recovery_key_updated_at = timezone.now()
    account.save(update_fields=["recovery_auth_hash", "wrapped_dek_recovery", "recovery_key_updated_at"])
    return {"updated_at": account.recovery_key_updated_at.isoformat()}


@api(("GET",))
def recovery_material(request):
    """Returns the DEK wrapped under the recovery key.

    Harmless to expose: it is useless without the 256-bit recovery key. For
    unknown users a random-looking dummy is returned (no account enumeration).
    """
    username = v.username(request.GET)
    account = Account.objects.filter(username=username).first()
    if account is None:
        fake = hashlib.sha512(b"recovery:" + username.encode() + fake_salt(username).encode()).digest()
        return {"wrapped_dek_recovery": "v1." + base64.b64encode(fake[:60]).decode()}
    return {"wrapped_dek_recovery": account.wrapped_dek_recovery}


@api(("POST",))
def recover(request):
    d = json_body(request)
    username = v.username(d)
    keys = (f"r:{username}", f"ip:{_client_ip(request)}")
    for k in keys:
        login_limiter.check(k)
    rkey = v.b64_key(d, "recovery_auth_key")
    account = Account.objects.filter(username=username).first()
    if account is None or not verify_key(account.recovery_auth_hash, rkey):
        for k in keys:
            login_limiter.fail(k)
        raise ApiError(401, "invalid recovery key")
    if not account.is_active:
        raise ApiError(403, "account disabled")
    account.kdf_salt = v.salt(d)
    account.kdf_params = v.kdf_params(d)
    account.auth_hash = hash_key(v.b64_key(d, "auth_key"))
    account.wrapped_dek = v.wrapped(d, "wrapped_dek")
    with transaction.atomic():
        account.save()
        _revoke_all(account)
        return _issue_tokens(account, v.device_name(d))


def delete_account_data(account: Account) -> None:
    """Deletes an account with all its rows and attachment files."""
    with transaction.atomic():
        for model in (FieldValue, ChangeLog, Blob, RefreshToken):
            model.objects.filter(account=account).delete()
        account_id = account.id
        account.delete()
    shutil.rmtree(settings.DATA_DIR / "blobs" / str(account_id), ignore_errors=True)


@api(("POST",))
def delete_account(request):
    account = authenticate(request)
    d = json_body(request)
    if not verify_key(account.auth_hash, v.b64_key(d, "auth_key")):
        raise ApiError(401, "wrong password")
    delete_account_data(account)
