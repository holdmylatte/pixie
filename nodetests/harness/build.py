"""Builds Pixie with a test signing key and publishes it on a node.

`zig build -Dsigning-key=<keys/pixie-test.key>` signs the site with a key made
for the tests (a 32-byte seed as hex, which freenet-pack reads from a .key
path), so the tests never need or touch the real `pixie` key. Another key is
another Pixie id; every node in a run gets the same build, so they all run the
same Pixie (as two people with the same release would).
"""
import os
import pathlib
import re
import secrets
import subprocess

from .node import tool

PROJECT = pathlib.Path(__file__).resolve().parents[2]


def key_file(keys_dir: pathlib.Path, name: str) -> pathlib.Path:
    """A test signing key, made once."""
    keys_dir.mkdir(parents=True, exist_ok=True)
    p = keys_dir / f"{name}.key"
    if not p.exists():
        p.write_text(secrets.token_hex(32) + "\n")
    return p


class Site:
    """The packed Pixie site (web_container.wasm, params.bin, state.bin, site.txt)."""

    def __init__(self, dir: pathlib.Path):
        self.dir = dir
        self.info = (dir / "site.txt").read_text()

    @property
    def key(self) -> str:
        return re.search(r"contract key:\s*(\S+)", self.info).group(1)

    def publish(self, node) -> str:
        r = subprocess.run(
            [tool("fdev"), "--port", str(node.port), "publish",
             "--code", str(self.dir / "web_container.wasm"),
             "--parameters", str(self.dir / "params.bin"),
             "contract", "--state", str(self.dir / "state.bin")],
            capture_output=True, text=True, timeout=300)
        if r.returncode != 0 or "successfully" not in r.stdout + r.stderr:
            raise RuntimeError(f"fdev publish failed:\n{r.stdout[-2000:]}\n{r.stderr[-2000:]}")
        return node.site_url(self.key)


def build(out: pathlib.Path, keys: pathlib.Path) -> Site:
    """`zig build` into `<out>/build` with the test key; the Wasm comes from Zig's cache."""
    prefix = out / "build"
    args = ["zig", "build", "-p", str(prefix), f"-Dsigning-key={key_file(keys, 'pixie-test')}"]
    # e.g. NODETESTS_ZIG_ARGS="--fork=$HOME/dev/freenet/freenet-zig": test a local library change
    args += os.environ.get("NODETESTS_ZIG_ARGS", "").split()
    r = subprocess.run(args, cwd=PROJECT, capture_output=True, text=True, timeout=1800)
    if r.returncode != 0:
        raise RuntimeError(f"zig build failed:\n{r.stderr[-4000:]}")
    return Site(prefix / "site")
