"""A Freenet node in its own directories and on its own ports, bound to loopback:
a network-mode gateway with no peers (`--is-gateway --skip-load-from-network`),
or a peer of one (cluster.py). Taken from freenet-coin's nodetests.

Never the app's node: port 7509 and the app's data directory are refused.
Telemetry goes to a dead local port (`--telemetry-endpoint`), since
`--telemetry-enabled` can't be turned off from the command line.
"""
import os
import pathlib
import shutil
import socket
import subprocess
import time

FREENET_DIR = pathlib.Path(os.environ.get("FREENET_BIN_DIR", "/Applications/Freenet.app/Contents/MacOS"))
APP_DATA = pathlib.Path.home() / "Library/Application Support/The-Freenet-Project-Inc.Freenet"


def tool(name):
    """`freenet-bin` or `fdev`: from FREENET_BIN_DIR (default: the macOS app), else PATH."""
    p = FREENET_DIR / name
    if p.exists():
        return str(p)
    found = shutil.which(name)
    if not found:
        raise RuntimeError(f"{name} not found: set FREENET_BIN_DIR to the directory holding freenet-bin and fdev")
    return found


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Node:
    def __init__(self, root: pathlib.Path, port: int | None = None, mode: str = "network"):
        self.root = pathlib.Path(root).resolve()
        if APP_DATA.resolve() in [self.root, *self.root.parents]:
            raise RuntimeError(f"refusing to run a test node in the app's own directory {APP_DATA}")
        self.port = port or free_port()
        self.network_port = free_port()
        if mode not in ("network", "local"):
            raise ValueError(f"mode {mode}: network or local")
        self.mode = mode
        if self.port == 7509:
            raise RuntimeError("port 7509 is the app's own node")
        self.proc = None

    @property
    def base(self):
        return f"http://127.0.0.1:{self.port}"

    def site_url(self, key):
        return f"{self.base}/v1/contract/web/{key}/"

    def start(self, timeout=30):
        if self.root.exists():
            shutil.rmtree(self.root)
        for d in ("config", "data", "log"):
            (self.root / d).mkdir(parents=True)
        self.out = open(self.root / "stdout.txt", "wb")
        self.proc = subprocess.Popen(
            [tool("freenet-bin"), *self.mode_args(),
             "--ws-api-port", str(self.port),
             "--config-dir", str(self.root / "config"),
             "--data-dir", str(self.root / "data"),
             "--log-dir", str(self.root / "log"),
             "--disable-auto-update",
             "--telemetry-endpoint", "http://127.0.0.1:9"],
            stdout=self.out, stderr=subprocess.STDOUT)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"the node exited ({self.proc.returncode}): {self.log_tail()}")
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.5).close()
                self.check_loopback()
                return self
            except OSError:
                time.sleep(0.25)
        self.stop_now()
        raise RuntimeError(f"the node didn't open port {self.port} in {timeout} s")

    def mode_args(self):
        """A network-mode gateway with no peers, bound to loopback (the default); or a local node,
        whose prompts go to the page (`test_local_confirm.py`)."""
        if self.mode == "local":
            return ["local"]
        return ["network", "--is-gateway", "--skip-load-from-network",
                "--network-address", "127.0.0.1", "--network-port", str(self.network_port),
                "--public-network-address", "127.0.0.1", "--public-network-port", str(self.network_port)]

    def check_loopback(self):
        """Fails unless every socket of the test node is on loopback: it must never reach the
        real Freenet network (it is a network-mode node, though a gateway with no peers bound to
        127.0.0.1), so nothing a test publishes can leave this machine."""
        if not self.proc or self.proc.poll() is not None:
            return
        out = subprocess.run(["lsof", "-nP", "-a", "-p", str(self.proc.pid), "-i"], capture_output=True, text=True).stdout
        outside = []
        for line in out.splitlines()[1:]:
            name = line.split()[8] if len(line.split()) > 8 else ""
            for end in name.replace("->", " ").split():
                host = end.rsplit(":", 1)[0].strip("[]")
                if host not in ("127.0.0.1", "::1", "localhost"):
                    outside.append(line)
        if outside:
            self.stop_now()
            raise RuntimeError("the test node has a socket off loopback; stopped it:\n" + "\n".join(outside))

    def stop(self):
        self.check_loopback()
        self.stop_now()

    def stop_now(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(10)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.proc = None

    def log_tail(self, n=20):
        try:
            return "\n".join((self.root / "stdout.txt").read_text(errors="replace").splitlines()[-n:])
        except OSError:
            return ""

    def errors(self):
        """ERROR lines from the node's logs (the error log and stdout)."""
        out = []
        for f in sorted((self.root / "log").glob("*.log")) + [self.root / "stdout.txt"]:
            try:
                out += [l for l in f.read_text(errors="replace").splitlines() if " ERROR " in l]
            except OSError:
                pass
        return out
