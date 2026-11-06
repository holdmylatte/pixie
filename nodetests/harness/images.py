"""Test images: small PNGs, different for every seed (so every one gets its own
key), written with the standard library only."""
import pathlib
import random
import struct
import zlib


def png(width: int, height: int, seed: int) -> bytes:
    """A PNG of colored blocks and noise, determined by `seed`."""
    rnd = random.Random(seed)
    base = [rnd.randrange(256) for _ in range(3)]
    rows = bytearray()
    for y in range(height):
        rows.append(0)  # filter: none
        for x in range(width):
            block = ((x // 16) + (y // 16)) % 2
            for c in range(3):
                rows.append((base[c] + block * 90 + rnd.randrange(24)) % 256)

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(bytes(rows), 6))
            + chunk(b"IEND", b""))


def write_pngs(dir: pathlib.Path, prefix: str, count: int, seed: int = 0, size=(240, 160)) -> list[pathlib.Path]:
    """`count` different PNGs in `dir`, named `<prefix>-<n>.png`."""
    dir.mkdir(parents=True, exist_ok=True)
    paths = []
    for n in range(count):
        p = dir / f"{prefix}-{n + 1}.png"
        p.write_bytes(png(*size, seed * 1000 + n))
        paths.append(p)
    return paths


def write_not_an_image(dir: pathlib.Path, name: str = "not-an-image.png") -> pathlib.Path:
    """A file that says .png but isn't one: the browser can't decode it."""
    dir.mkdir(parents=True, exist_ok=True)
    p = dir / name
    p.write_text("this is text, not an image\n")
    return p


def quadrants(width: int, height: int, colors=((255, 0, 0), (0, 200, 0), (0, 0, 255), (255, 255, 255))) -> bytes:
    """A PNG in four flat quadrants: top-left, top-right, bottom-left, bottom-right
    (red, green, blue, white by default), so a rotation or a crop can be told
    apart from the pixels, even after lossy re-encoding."""
    tl, tr, bl, br = (bytes(c) for c in colors)
    top = b"\x00" + tl * (width // 2) + tr * (width - width // 2)
    bottom = b"\x00" + bl * (width // 2) + br * (width - width // 2)
    rows = top * (height // 2) + bottom * (height - height // 2)

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 6))
            + chunk(b"IEND", b""))


def write_quadrants(dir: pathlib.Path, name: str, width: int, height: int) -> pathlib.Path:
    dir.mkdir(parents=True, exist_ok=True)
    p = dir / name
    p.write_bytes(quadrants(width, height))
    return p
