import time

from refclient import Replica, hash_element


def pair(client, user="user1"):
    a = Replica(client)
    a.register(user, "password-1")
    b = Replica(client)
    assert b.login(user, "password-1").status_code == 200
    return a, b


def test_basic_two_device_sync(client):
    a, b = pair(client)
    a.set("rec-00000001", "title", "Idea A")
    a.set("rec-00000001", "status", "idea")
    a.sync()
    b.sync()
    assert b.get("rec-00000001", "title") == "Idea A"
    assert b.hash == a.hash


def test_up_to_date_check_skips_pull(client):
    a, _ = pair(client)
    a.set("rec-00000001", "title", "x")
    a.sync()
    assert a.sync()["skipped"] is True


def test_only_changed_fields_are_pushed_and_pulled(client):
    a, b = pair(client)
    for i in range(20):
        a.set(f"rec-{i:08d}", "title", f"t{i}")
        a.set(f"rec-{i:08d}", "body", "long body " * 10)
    a.sync()
    b.sync()

    a.set("rec-00000005", "status", "done")
    stats = a.sync()
    assert stats["pushed"] == 1
    stats = b.sync()
    assert stats["pulled"] == 1
    assert b.get("rec-00000005", "status") == "done"


def test_field_level_merge_of_concurrent_edits(client):
    a, b = pair(client)
    a.set("rec-00000001", "title", "orig")
    a.set("rec-00000001", "priority", "low")
    a.sync()
    b.sync()

    # Offline concurrent edits to different fields: both survive.
    a.set("rec-00000001", "title", "edited on A")
    b.set("rec-00000001", "priority", "high")
    a.sync()
    b.sync()
    a.sync()
    for r in (a, b):
        assert r.get("rec-00000001", "title") == "edited on A"
        assert r.get("rec-00000001", "priority") == "high"
    assert a.hash == b.hash


def test_same_field_last_writer_wins(client):
    a, b = pair(client)
    a.set("rec-00000001", "title", "from A")
    time.sleep(0.005)
    b.set("rec-00000001", "title", "from B (newer)")
    b.sync()
    a.sync()  # A's older write is rejected as stale and B's value pulled
    b.sync()
    assert a.get("rec-00000001", "title") == "from B (newer)"
    assert b.get("rec-00000001", "title") == "from B (newer)"
    assert a.hash == b.hash


def test_server_hash_matches_client_formula(client):
    a, _ = pair(client)
    a.set("rec-00000001", "title", "t")
    a.set("rec-00000002", "title", "t")
    a.set("rec-00000001", "title", "t2")
    a.sync()
    st = client.get("/api/v1/sync/state", headers=a.h).json()
    expected = 0
    for (rid, f), (_, _, hlc) in a.fields.items():
        expected ^= hash_element(rid, f, hlc)
    assert int(st["state_hash"], 16) == expected


def test_divergence_triggers_full_resync(client):
    a, b = pair(client)
    a.set("rec-00000001", "title", "t")
    a.sync()
    b.sync()
    # Simulate local corruption on B with the cursor unchanged.
    b.fields.clear()
    b.hash = 12345
    a.set("rec-00000002", "title", "u")
    a.sync()
    stats = b.sync()
    assert stats["full"] is True
    assert b.get("rec-00000001", "title") == "t"
    assert b.hash == a.hash


def test_pagination(client):
    a, b = pair(client)
    for i in range(120):
        a.set(f"rec-{i:08d}", "title", i)
    a.sync()
    stats = b.sync()
    assert stats["pulled"] == 120
    assert b.hash == a.hash


def test_idempotent_push_retry(client):
    a, _ = pair(client)
    a.set("rec-00000001", "title", "t")
    _, _, hlc = a.fields[("rec-00000001", "title")]
    body = {"changes": [{"record_id": "rec-00000001", "collection": "item", "field": "title", "value": "v1.AAAA", "hlc": hlc}]}
    r1 = client.post("/api/v1/sync/push", json=body, headers=a.h).json()
    r2 = client.post("/api/v1/sync/push", json=body, headers=a.h).json()
    assert r1["version"] == r2["version"] == 1
    assert r2["accepted"] == 1 and r2["rejected"] == []


def test_future_clock_rejected(client):
    a, _ = pair(client)
    far = int(time.time() * 1000) + 10 * 24 * 3600 * 1000
    body = {"changes": [{"record_id": "rec-00000001", "collection": "item", "field": "title", "value": None, "hlc": f"{far:013d}:00000:{a.node}"}]}
    r = client.post("/api/v1/sync/push", json=body, headers=a.h).json()
    assert r["rejected"][0]["reason"] == "clock_skew"


def test_history(client):
    a, _ = pair(client)
    for v in ("v1", "v2", "v3"):
        a.set("rec-00000001", "title", v)
        a.sync()
    h = client.get("/api/v1/sync/records/rec-00000001/history", headers=a.h).json()
    assert len(h["entries"]) == 3
    assert h["entries"][0]["version"] > h["entries"][-1]["version"]


def test_users_are_isolated(client):
    a, _ = pair(client, "user-a")
    c, _ = pair(client, "user-c")
    a.set("rec-00000001", "title", "private")
    a.sync()
    c.sync()
    assert c.get("rec-00000001", "title") is None


def test_ciphertext_on_server(client):
    a, _ = pair(client)
    a.set("rec-00000001", "title", "TOP SECRET IDEA")
    a.sync()
    r = client.get("/api/v1/sync/changes", headers=a.h).json()
    assert "TOP SECRET" not in r["changes"][0]["value"]
    assert r["changes"][0]["value"].startswith("v1.")


def test_blobs(client):
    a, _ = pair(client)
    bid = "0123456789abcdef0123456789abcdef"
    r = client.put(f"/api/v1/blobs/{bid}", content=b"\x00\x01cipher", headers=a.h)
    assert r.status_code == 201
    assert client.get(f"/api/v1/blobs/{bid}", headers=a.h).content == b"\x00\x01cipher"
    assert client.put(f"/api/v1/blobs/{bid}", content=b"other", headers=a.h).json()["existing"]
    assert client.put("/api/v1/blobs/../../etc", content=b"x", headers=a.h).status_code in (400, 404)
    big = b"x" * (1024 * 1024 + 1)
    assert client.put("/api/v1/blobs/" + "f" * 32, content=big, headers=a.h).status_code == 413
    assert client.delete(f"/api/v1/blobs/{bid}", headers=a.h).status_code == 204
    assert client.get(f"/api/v1/blobs/{bid}", headers=a.h).status_code == 404
