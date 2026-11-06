"""X25519 (RFC 7748), only to derive a test gateway's public key from its secret: the node keeps
its transport secret key as hex in data/secrets/transport_keypair, and peers need the public key
in `--gateway`. Plain Python, no dependency; `python3 harness/x25519.py` checks the RFC vector."""
P = 2**255 - 19
A24 = 121665
def _decode_scalar(k: bytes) -> int:
    b = bytearray(k); b[0] &= 248; b[31] &= 127; b[31] |= 64
    return int.from_bytes(b, "little")
def x25519(k: bytes, u: int) -> int:
    k = _decode_scalar(k); x1 = u; x2, z2, x3, z3, swap = 1, 0, u, 1, 0
    for t in reversed(range(255)):
        kt = (k >> t) & 1; swap ^= kt
        if swap: x2, x3, z2, z3 = x3, x2, z3, z2
        swap = kt
        A = (x2 + z2) % P; AA = A * A % P; B = (x2 - z2) % P; BB = B * B % P; E = (AA - BB) % P
        C = (x3 + z3) % P; D = (x3 - z3) % P; DA = D * A % P; CB = C * B % P
        x3 = (DA + CB) ** 2 % P; z3 = x1 * (DA - CB) ** 2 % P; x2 = AA * BB % P; z2 = E * (AA + A24 * E) % P
    if swap: x2, x3, z2, z3 = x3, x2, z3, z2
    return x2 * pow(z2, P - 2, P) % P
def public_key(secret: bytes) -> bytes:
    return x25519(secret, 9).to_bytes(32, "little")
if __name__ == "__main__":
    # RFC 7748 section 6.1: Alice's keys
    sk = bytes.fromhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    assert public_key(sk).hex() == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
    print("rfc7748 vector ok")
