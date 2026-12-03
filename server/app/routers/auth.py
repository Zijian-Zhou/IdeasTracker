import shutil
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from sqlalchemy import delete, select, update
from sqlalchemy.orm import Session

from ..config import get_settings
from ..db import get_session
from ..models import RefreshToken, User
from ..schemas import (
    USERNAME_RE,
    ChangePasswordIn,
    DeleteAccountIn,
    LoginIn,
    PreloginOut,
    RecoverIn,
    RecoveryMaterialOut,
    RefreshIn,
    RegisterIn,
    TokenOut,
)
from ..security import (
    DEFAULT_KDF_PARAMS,
    b64decode_strict,
    create_access_token,
    current_user_id,
    fake_salt,
    hash_key,
    login_limiter,
    new_refresh_token,
    sha256_hex,
    verify_dummy,
    verify_key,
)

router = APIRouter(prefix="/api/v1/auth", tags=["auth"])


def _norm(username: str) -> str:
    return username.strip().lower()


def _issue_tokens(db: Session, user: User, device_name: str) -> TokenOut:
    access, ttl = create_access_token(user.id)
    refresh, refresh_hash = new_refresh_token()
    db.add(
        RefreshToken(
            user_id=user.id,
            token_hash=refresh_hash,
            device_name=device_name[:128],
            expires_at=datetime.now(timezone.utc)
            + timedelta(days=get_settings().refresh_token_ttl_days),
        )
    )
    db.commit()
    return TokenOut(
        access_token=access,
        refresh_token=refresh,
        expires_in=ttl,
        user_id=user.id,
        username=user.username,
        wrapped_dek=user.wrapped_dek,
    )


@router.post("/register", response_model=TokenOut, status_code=201)
def register(body: RegisterIn, db: Session = Depends(get_session)) -> TokenOut:
    if not get_settings().allow_registration:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "registration disabled")
    username = _norm(body.username)
    if db.scalar(select(User.id).where(User.username == username)) is not None:
        raise HTTPException(status.HTTP_409_CONFLICT, "username taken")
    b64decode_strict(body.kdf_salt, min_len=16, max_len=32)
    auth_key = b64decode_strict(body.auth_key, min_len=32, max_len=64)
    recovery_key = b64decode_strict(body.recovery_auth_key, min_len=32, max_len=64)
    user = User(
        username=username,
        kdf_salt=body.kdf_salt,
        kdf_params=body.kdf_params.model_dump(),
        auth_hash=hash_key(auth_key),
        wrapped_dek=body.wrapped_dek,
        recovery_auth_hash=hash_key(recovery_key),
        wrapped_dek_recovery=body.wrapped_dek_recovery,
        version=0,
        state_hash="0" * 64,
        storage_bytes=0,
    )
    db.add(user)
    db.flush()
    return _issue_tokens(db, user, "")


@router.get("/prelogin", response_model=PreloginOut)
def prelogin(
    username: str = Query(pattern=USERNAME_RE), db: Session = Depends(get_session)
) -> PreloginOut:
    username = _norm(username)
    user = db.scalar(select(User).where(User.username == username))
    if user is None:
        return PreloginOut(kdf_salt=fake_salt(username), kdf_params=DEFAULT_KDF_PARAMS)
    return PreloginOut(kdf_salt=user.kdf_salt, kdf_params=user.kdf_params)


@router.post("/login", response_model=TokenOut)
def login(body: LoginIn, request: Request, db: Session = Depends(get_session)) -> TokenOut:
    username = _norm(body.username)
    ip = request.client.host if request.client else "?"
    keys = (f"u:{username}", f"ip:{ip}")
    for k in keys:
        login_limiter.check(k)
    auth_key = b64decode_strict(body.auth_key, min_len=32, max_len=64)
    user = db.scalar(select(User).where(User.username == username))
    if user is None:
        verify_dummy(auth_key)
        ok = False
    else:
        ok = verify_key(user.auth_hash, auth_key)
    if not ok or user is None:
        for k in keys:
            login_limiter.fail(k)
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid username or password")
    login_limiter.reset(f"u:{username}")
    return _issue_tokens(db, user, body.device_name)


@router.post("/refresh", response_model=TokenOut)
def refresh(body: RefreshIn, db: Session = Depends(get_session)) -> TokenOut:
    row = db.scalar(
        select(RefreshToken).where(RefreshToken.token_hash == sha256_hex(body.refresh_token))
    )
    now = datetime.now(timezone.utc)
    if row is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid refresh token")
    expires = row.expires_at if row.expires_at.tzinfo else row.expires_at.replace(tzinfo=timezone.utc)
    if row.revoked:
        # Reuse of a rotated token: assume theft, revoke the whole family.
        db.execute(
            update(RefreshToken).where(RefreshToken.user_id == row.user_id).values(revoked=True)
        )
        db.commit()
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid refresh token")
    if expires < now:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "refresh token expired")
    row.revoked = True  # rotate
    user = db.get(User, row.user_id)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid refresh token")
    return _issue_tokens(db, user, row.device_name)


@router.post("/logout", status_code=204)
def logout(body: RefreshIn, db: Session = Depends(get_session)) -> None:
    db.execute(
        update(RefreshToken)
        .where(RefreshToken.token_hash == sha256_hex(body.refresh_token))
        .values(revoked=True)
    )
    db.commit()


@router.post("/change-password", response_model=TokenOut)
def change_password(
    body: ChangePasswordIn,
    uid: int = Depends(current_user_id),
    db: Session = Depends(get_session),
) -> TokenOut:
    user = db.get(User, uid)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "unknown user")
    login_limiter.check(f"cp:{uid}")
    if not verify_key(user.auth_hash, b64decode_strict(body.old_auth_key, min_len=32, max_len=64)):
        login_limiter.fail(f"cp:{uid}")
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "wrong password")
    b64decode_strict(body.kdf_salt, min_len=16, max_len=32)
    user.kdf_salt = body.kdf_salt
    user.kdf_params = body.kdf_params.model_dump()
    user.auth_hash = hash_key(b64decode_strict(body.auth_key, min_len=32, max_len=64))
    user.wrapped_dek = body.wrapped_dek
    db.execute(update(RefreshToken).where(RefreshToken.user_id == uid).values(revoked=True))
    return _issue_tokens(db, user, body.device_name)


@router.get("/recovery-material", response_model=RecoveryMaterialOut)
def recovery_material(
    username: str = Query(pattern=USERNAME_RE), db: Session = Depends(get_session)
) -> RecoveryMaterialOut:
    """Returns the DEK wrapped under the recovery key.

    Harmless to expose: it is useless without the 256-bit recovery key. For
    unknown users a random-looking dummy is returned (no account enumeration).
    """
    user = db.scalar(select(User).where(User.username == _norm(username)))
    if user is None:
        import base64
        import hashlib

        fake = hashlib.sha512(b"recovery:" + username.encode() + fake_salt(username).encode()).digest()
        return RecoveryMaterialOut(wrapped_dek_recovery="v1." + base64.b64encode(fake[:60]).decode())
    return RecoveryMaterialOut(wrapped_dek_recovery=user.wrapped_dek_recovery)


@router.post("/recover", response_model=TokenOut)
def recover(body: RecoverIn, request: Request, db: Session = Depends(get_session)) -> TokenOut:
    username = _norm(body.username)
    ip = request.client.host if request.client else "?"
    keys = (f"r:{username}", f"ip:{ip}")
    for k in keys:
        login_limiter.check(k)
    rkey = b64decode_strict(body.recovery_auth_key, min_len=32, max_len=64)
    user = db.scalar(select(User).where(User.username == username))
    if user is None or not verify_key(user.recovery_auth_hash, rkey):
        for k in keys:
            login_limiter.fail(k)
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "invalid recovery key")
    b64decode_strict(body.kdf_salt, min_len=16, max_len=32)
    user.kdf_salt = body.kdf_salt
    user.kdf_params = body.kdf_params.model_dump()
    user.auth_hash = hash_key(b64decode_strict(body.auth_key, min_len=32, max_len=64))
    user.wrapped_dek = body.wrapped_dek
    db.execute(update(RefreshToken).where(RefreshToken.user_id == user.id).values(revoked=True))
    return _issue_tokens(db, user, body.device_name)


@router.post("/delete-account", status_code=204)
def delete_account(
    body: DeleteAccountIn,
    uid: int = Depends(current_user_id),
    db: Session = Depends(get_session),
) -> None:
    user = db.get(User, uid)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "unknown user")
    if not verify_key(user.auth_hash, b64decode_strict(body.auth_key, min_len=32, max_len=64)):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "wrong password")
    from ..models import Blob, ChangeLog, FieldValue

    for model in (FieldValue, ChangeLog, Blob, RefreshToken):
        db.execute(delete(model).where(model.user_id == uid))
    db.delete(user)
    db.commit()
    shutil.rmtree(get_settings().data_dir / "blobs" / str(uid), ignore_errors=True)
