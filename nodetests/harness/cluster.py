"""Several Freenet nodes on loopback: a gateway and peers, each with its own
directories and ports, every socket checked to stay on loopback, so nothing a test
does reaches the real Freenet network.

Taken from freenet-coin's nodetests. A peer joins with `--skip-load-from-network --gateway 127.0.0.1:<port>,<key>`: no
public gateway list, only ours. Measured 2026-11-06 (freenet-bin 0.2.155): peers
connect to the gateway and to each other within seconds.
"""
import pathlib
import re
import subprocess
import time

from .node import Node, tool
from .x25519 import public_key


class Peer(Node):
    """A network-mode node that joins the given gateway only."""

    def __init__(self, root: pathlib.Path, gateway: str):
        super().__init__(root)
        self.gateway = gateway

    def mode_args(self):
        return ["network", "--skip-load-from-network", "--gateway", self.gateway,
                "--network-address", "127.0.0.1", "--network-port", str(self.network_port),
                "--public-network-address", "127.0.0.1", "--public-network-port", str(self.network_port)]


def connections(node: Node) -> int:
    """How many peers `node` is connected to (`fdev query`)."""
    r = subprocess.run([tool("fdev"), "--port", str(node.port), "query"], capture_output=True, text=True, timeout=30)
    return len(re.findall(r"\|\s*\S+\s*\|\s*127\.0\.0\.1:\d+\s*\|", r.stdout + r.stderr))


class Cluster:
    """A gateway (`nodes[0]`) and `peers` peers, started and connected."""

    def __init__(self, root: pathlib.Path, peers: int = 2):
        self.root = root
        self.nodes: list[Node] = []
        self.peers = peers

    def start(self, timeout=90):
        gw = Node(self.root / "gateway").start()
        self.nodes.append(gw)
        key_file = gw.root / "data" / "secrets" / "transport_keypair"
        deadline = time.time() + 30
        while not key_file.exists() and time.time() < deadline:
            time.sleep(0.25)
        secret = bytes.fromhex(key_file.read_text().strip()[:64])
        gateway = f"127.0.0.1:{gw.network_port},{public_key(secret).hex()}"
        for i in range(self.peers):
            self.nodes.append(Peer(self.root / f"peer{i + 1}", gateway).start())
        # every peer connected to the gateway and to every other peer
        deadline = time.time() + timeout
        want = len(self.nodes) - 1
        while True:
            counts = [connections(n) for n in self.nodes[1:]]
            if all(c >= want for c in counts):
                break
            if time.time() > deadline:
                raise RuntimeError(f"peers not connected after {timeout} s: {counts} (want {want} each)")
            time.sleep(1)
        for n in self.nodes:
            n.check_loopback()
        return self

    def stop(self):
        for n in self.nodes:
            try:
                n.stop()
            finally:
                n.stop_now()

    def errors(self):
        return [e for n in self.nodes for e in n.errors()]
