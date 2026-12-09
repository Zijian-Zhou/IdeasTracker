"""Encrypted attachment storage. Blobs are opaque ciphertext produced by the client."""

import os
import re
import uuid
from pathlib import Path

from django.conf import settings
from django.db import transaction
from django.db.models import F
from django.http import FileResponse

from .errors import ApiError, api
from .models import Account, Blob
from .security import authenticate, cfg

BLOB_ID_RE = re.compile(r"^[0-9a-f]{32}$")


def _path(account_id: int, blob_id: str) -> Path:
    if not BLOB_ID_RE.match(blob_id):
        raise ApiError(400, "bad blob id")
    return settings.DATA_DIR / "blobs" / str(account_id) / blob_id


@api(("PUT", "GET", "DELETE"))
def blob(request, blob_id: str):
    account = authenticate(request)
    path = _path(account.id, blob_id)
    if request.method == "PUT":
        return _upload(request, account, blob_id, path)
    if request.method == "GET":
        if not Blob.objects.filter(account=account, blob_id=blob_id).exists() or not path.exists():
            raise ApiError(404, "not found")
        return FileResponse(open(path, "rb"), content_type="application/octet-stream")
    # DELETE
    with transaction.atomic():
        row = Blob.objects.filter(account=account, blob_id=blob_id).first()
        if row is None:
            return None
        Account.objects.filter(pk=account.pk).update(storage_bytes=F("storage_bytes") - row.size)
        row.delete()
    path.unlink(missing_ok=True)
    return None


def _upload(request, account: Account, blob_id: str, path: Path):
    if Blob.objects.filter(account=account, blob_id=blob_id).exists():
        return {"blob_id": blob_id, "existing": True}, 201  # blobs are immutable
    max_blob, quota = cfg("MAX_BLOB_BYTES"), cfg("MAX_USER_STORAGE_BYTES")
    declared = int(request.META.get("CONTENT_LENGTH") or 0)
    if declared > max_blob:
        raise ApiError(413, "blob too large")
    if account.storage_bytes + declared > quota:
        raise ApiError(507, "quota exceeded")

    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(f".{uuid.uuid4().hex}.part")
    size = 0
    try:
        with open(tmp, "wb") as fh:
            while chunk := request.read(64 * 1024):
                size += len(chunk)
                if size > max_blob:
                    raise ApiError(413, "blob too large")
                if account.storage_bytes + size > quota:
                    raise ApiError(507, "quota exceeded")
                fh.write(chunk)
        if size == 0:
            raise ApiError(400, "empty blob")
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()

    with transaction.atomic():
        _, created = Blob.objects.get_or_create(account=account, blob_id=blob_id, defaults={"size": size})
        if created:
            Account.objects.filter(pk=account.pk).update(storage_bytes=F("storage_bytes") + size)
    return {"blob_id": blob_id, "size": size}, 201
