"""Order-independent state hash.

state_hash = XOR over all current fields of SHA-256(record_id \\x1f field \\x1f hlc)

Because the HLC uniquely identifies a write (it embeds the writer's device id),
two replicas with the same hash hold the same winning write for every field.
XOR makes it incrementally maintainable: replacing a field's write is
``h ^= H(old) ^ H(new)``. Clients compute exactly the same function.
"""

import hashlib

ZERO = "0" * 64


def element(record_id: str, field: str, hlc: str) -> int:
    data = f"{record_id}\x1f{field}\x1f{hlc}".encode()
    return int.from_bytes(hashlib.sha256(data).digest(), "big")


def to_hex(value: int) -> str:
    return value.to_bytes(32, "big").hex()


def from_hex(value: str) -> int:
    return int(value, 16)
