"""Incremental, field-level, last-writer-wins sync.

Push: client sends only the fields that changed (ciphertext + HLC).
      For each field the write with the greater HLC wins. Every accepted write
      gets its own server version number and updates the XOR state hash.
Pull: client asks for every current field whose version is > its cursor.
      Only the latest value of each field is sent (implicit compaction).
State: version + hash, so a client can confirm "already up to date" in one
      tiny request.
"""

import time

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..config import get_settings
from ..db import get_session
from ..models import ChangeLog, FieldValue, User
from ..schemas import (
    RECORD_ID_RE,
    HistoryOut,
    PullOut,
    PushIn,
    PushOut,
    Rejected,
    ServerChange,
    StateOut,
)
from ..security import current_user_id
from ..statehash import element, from_hex, to_hex

router = APIRouter(prefix="/api/v1/sync", tags=["sync"])


def _user(db: Session, uid: int, *, lock: bool = False) -> User:
    stmt = select(User).where(User.id == uid)
    if lock:
        stmt = stmt.with_for_update()
    user = db.scalar(stmt)
    if user is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "unknown user")
    return user


@router.get("/state", response_model=StateOut)
def state(uid: int = Depends(current_user_id), db: Session = Depends(get_session)) -> StateOut:
    user = _user(db, uid)
    return StateOut(version=user.version, state_hash=user.state_hash)


@router.post("/push", response_model=PushOut)
def push(
    body: PushIn, uid: int = Depends(current_user_id), db: Session = Depends(get_session)
) -> PushOut:
    settings = get_settings()
    if len(body.changes) > settings.max_push_changes:
        raise HTTPException(413, "too many changes")

    user = _user(db, uid, lock=True)
    h = from_hex(user.state_hash)
    version = user.version
    accepted = 0
    rejected: list[Rejected] = []
    max_ms = int(time.time() * 1000) + settings.max_clock_skew_ms

    # Within one batch keep only the newest write per field.
    latest: dict[tuple[str, str], object] = {}
    for ch in body.changes:
        key = (ch.record_id, ch.field)
        prev = latest.get(key)
        if prev is None or ch.hlc > prev.hlc:  # type: ignore[attr-defined]
            latest[key] = ch

    for ch in latest.values():
        if int(ch.hlc[:13]) > max_ms:
            rejected.append(Rejected(record_id=ch.record_id, field=ch.field, reason="clock_skew"))
            continue
        row = db.get(FieldValue, (uid, ch.record_id, ch.field))
        if row is not None:
            if row.hlc == ch.hlc:
                accepted += 1  # idempotent retry
                continue
            if row.hlc > ch.hlc:
                rejected.append(Rejected(record_id=ch.record_id, field=ch.field, reason="stale"))
                continue
            h ^= element(row.record_id, row.field, row.hlc)
        version += 1
        h ^= element(ch.record_id, ch.field, ch.hlc)
        if row is None:
            row = FieldValue(user_id=uid, record_id=ch.record_id, field=ch.field)
            db.add(row)
        row.collection = ch.collection
        row.value = ch.value
        row.hlc = ch.hlc
        row.version = version
        db.add(
            ChangeLog(
                user_id=uid,
                version=version,
                record_id=ch.record_id,
                collection=ch.collection,
                field=ch.field,
                value=ch.value,
                hlc=ch.hlc,
            )
        )
        accepted += 1

    user.version = version
    user.state_hash = to_hex(h)
    db.commit()
    return PushOut(accepted=accepted, rejected=rejected, version=version, state_hash=user.state_hash)


@router.get("/changes", response_model=PullOut)
def pull(
    since: int = Query(0, ge=0),
    limit: int = Query(500, ge=1, le=2000),
    uid: int = Depends(current_user_id),
    db: Session = Depends(get_session),
) -> PullOut:
    user = _user(db, uid)
    rows = db.scalars(
        select(FieldValue)
        .where(FieldValue.user_id == uid, FieldValue.version > since)
        .order_by(FieldValue.version)
        .limit(limit + 1)
    ).all()
    has_more = len(rows) > limit
    rows = rows[:limit]
    cursor = rows[-1].version if rows else since
    return PullOut(
        changes=[
            ServerChange(
                record_id=r.record_id,
                collection=r.collection,
                field=r.field,
                value=r.value,
                hlc=r.hlc,
                version=r.version,
            )
            for r in rows
        ],
        has_more=has_more,
        cursor=cursor,
        version=user.version,
        state_hash=user.state_hash,
    )


@router.get("/records/{record_id}/history", response_model=HistoryOut)
def history(
    record_id: str,
    limit: int = Query(200, ge=1, le=1000),
    uid: int = Depends(current_user_id),
    db: Session = Depends(get_session),
) -> HistoryOut:
    import re

    if not re.match(RECORD_ID_RE, record_id):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "bad record id")
    rows = db.scalars(
        select(ChangeLog)
        .where(ChangeLog.user_id == uid, ChangeLog.record_id == record_id)
        .order_by(ChangeLog.version.desc())
        .limit(limit)
    ).all()
    return HistoryOut(
        entries=[
            ServerChange(
                record_id=r.record_id,
                collection=r.collection,
                field=r.field,
                value=r.value,
                hlc=r.hlc,
                version=r.version,
            )
            for r in rows
        ]
    )
