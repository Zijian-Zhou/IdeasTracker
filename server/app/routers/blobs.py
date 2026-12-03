"""Encrypted attachment storage. Blobs are opaque ciphertext produced by the client."""

import os
import re
import uuid
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Request, status
from fastapi.responses import FileResponse
from sqlalchemy.orm import Session

from ..config import get_settings
from ..db import get_session
from ..models import Blob, User
from ..security import current_user_id

router = APIRouter(prefix="/api/v1/blobs", tags=["blobs"])

BLOB_ID_RE = re.compile(r"^[0-9a-f]{32}$")


def _path(uid: int, blob_id: str) -> Path:
    if not BLOB_ID_RE.match(blob_id):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "bad blob id")
    return get_settings().data_dir / "blobs" / str(uid) / blob_id


@router.put("/{blob_id}", status_code=201)
async def upload(
    blob_id: str,
    request: Request,
    uid: int = Depends(current_user_id),
    db: Session = Depends(get_session),
) -> dict:
    settings = get_settings()
    path = _path(uid, blob_id)
    if db.get(Blob, (uid, blob_id)) is not None:
        return {"blob_id": blob_id, "existing": True}  # blobs are immutable

    user = db.get(User, uid)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "unknown user")

    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(f".{uuid.uuid4().hex}.part")
    size = 0
    try:
        with open(tmp, "wb") as fh:
            async for chunk in request.stream():
                size += len(chunk)
                if size > settings.max_blob_bytes:
                    raise HTTPException(413, "blob too large")
                if user.storage_bytes + size > settings.max_user_storage_bytes:
                    raise HTTPException(status.HTTP_507_INSUFFICIENT_STORAGE, "quota exceeded")
                fh.write(chunk)
        if size == 0:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "empty blob")
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()

    db.add(Blob(user_id=uid, blob_id=blob_id, size=size))
    user.storage_bytes += size
    db.commit()
    return {"blob_id": blob_id, "size": size}


@router.get("/{blob_id}")
def download(
    blob_id: str, uid: int = Depends(current_user_id), db: Session = Depends(get_session)
) -> FileResponse:
    path = _path(uid, blob_id)
    if db.get(Blob, (uid, blob_id)) is None or not path.exists():
        raise HTTPException(status.HTTP_404_NOT_FOUND, "not found")
    return FileResponse(path, media_type="application/octet-stream")


@router.delete("/{blob_id}", status_code=204)
def remove(
    blob_id: str, uid: int = Depends(current_user_id), db: Session = Depends(get_session)
) -> None:
    path = _path(uid, blob_id)
    row = db.get(Blob, (uid, blob_id))
    if row is None:
        return
    user = db.get(User, uid)
    if user is not None:
        user.storage_bytes = max(0, user.storage_bytes - row.size)
    db.delete(row)
    db.commit()
    path.unlink(missing_ok=True)
