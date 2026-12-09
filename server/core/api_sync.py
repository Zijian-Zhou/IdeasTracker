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

from django.db import transaction
from django.utils import timezone

from . import validate as v
from .errors import ApiError, api, json_body
from .models import Account, ChangeLog, FieldValue
from .security import authenticate, cfg
from .statehash import element, from_hex, to_hex


def _change(r) -> dict:
    return {
        "record_id": r.record_id,
        "collection": r.collection,
        "field": r.field,
        "value": r.value,
        "hlc": r.hlc,
        "version": r.version,
    }


def _touch(account: Account) -> None:
    now = timezone.now()
    if account.last_seen_at is None or (now - account.last_seen_at).total_seconds() > 60:
        Account.objects.filter(pk=account.pk).update(last_seen_at=now)


@api(("GET",))
def state(request):
    account = authenticate(request)
    _touch(account)
    return {"version": account.version, "state_hash": account.state_hash}


@api(("POST",))
def push(request):
    account_id = authenticate(request).id
    changes = v.changes(json_body(request))

    # Within one batch keep only the newest write per field.
    latest: dict[tuple[str, str], dict] = {}
    for ch in changes:
        key = (ch["record_id"], ch["field"])
        prev = latest.get(key)
        if prev is None or ch["hlc"] > prev["hlc"]:
            latest[key] = ch

    max_ms = int(time.time() * 1000) + cfg("MAX_CLOCK_SKEW_MS")
    accepted = 0
    rejected = []
    with transaction.atomic():
        account = Account.objects.select_for_update().get(pk=account_id)
        h = from_hex(account.state_hash)
        version = account.version
        existing = {
            (r.record_id, r.field): r
            for r in FieldValue.objects.filter(
                account=account, record_id__in={k[0] for k in latest}, field__in={k[1] for k in latest}
            )
        }
        logs = []
        for key, ch in latest.items():
            if int(ch["hlc"][:13]) > max_ms:
                rejected.append({"record_id": ch["record_id"], "field": ch["field"], "reason": "clock_skew"})
                continue
            row = existing.get(key)
            if row is not None:
                if row.hlc == ch["hlc"]:
                    accepted += 1  # idempotent retry
                    continue
                if row.hlc > ch["hlc"]:
                    rejected.append({"record_id": ch["record_id"], "field": ch["field"], "reason": "stale"})
                    continue
                h ^= element(row.record_id, row.field, row.hlc)
            version += 1
            h ^= element(ch["record_id"], ch["field"], ch["hlc"])
            if row is None:
                row = FieldValue(account=account, record_id=ch["record_id"], field=ch["field"])
            row.collection = ch["collection"]
            row.value = ch["value"]
            row.hlc = ch["hlc"]
            row.version = version
            row.save()
            logs.append(ChangeLog(account=account, version=version, **ch))
            accepted += 1
        ChangeLog.objects.bulk_create(logs)
        account.version = version
        account.state_hash = to_hex(h)
        account.last_seen_at = timezone.now()
        account.save(update_fields=["version", "state_hash", "last_seen_at"])
    return {"accepted": accepted, "rejected": rejected, "version": version, "state_hash": account.state_hash}


@api(("GET",))
def changes(request):
    account = authenticate(request)
    since = v.int_param(request, "since", 0, 0, 2**62)
    limit = v.int_param(request, "limit", 500, 1, 2000)
    rows = list(FieldValue.objects.filter(account=account, version__gt=since).order_by("version")[: limit + 1])
    has_more = len(rows) > limit
    rows = rows[:limit]
    return {
        "changes": [_change(r) for r in rows],
        "has_more": has_more,
        "cursor": rows[-1].version if rows else since,
        "version": account.version,
        "state_hash": account.state_hash,
    }


@api(("GET",))
def history(request, record_id: str):
    account = authenticate(request)
    if not v.RECORD_ID_RE.match(record_id):
        raise ApiError(400, "bad record id")
    limit = v.int_param(request, "limit", 200, 1, 1000)
    rows = ChangeLog.objects.filter(account=account, record_id=record_id).order_by("-version")[:limit]
    return {"entries": [_change(r) for r in rows]}
