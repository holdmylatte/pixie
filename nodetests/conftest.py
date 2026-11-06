"""Fixtures: a headless Chromium and one Pixie build for the session; per test
module, its own network of real Freenet nodes on loopback (a gateway, node A and
node B), Pixie published on A and B, and a browser context per node (two
people). Tests in a module run in order and share its network.
"""
import os
import pathlib

import pytest
from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parent
OUT = ROOT / "out"
KEYS = ROOT / "keys"
os.environ.setdefault("PLAYWRIGHT_BROWSERS_PATH", str(ROOT / ".browsers"))

from harness.build import build  # noqa: E402
from harness.cluster import Cluster  # noqa: E402
from harness.pixie import COPY_SPY, Page, Pixie  # noqa: E402


@pytest.fixture(scope="session")
def browser():
    with sync_playwright() as p:
        b = p.chromium.launch(headless=os.environ.get("HEADED") is None)
        yield b
        b.close()


@pytest.fixture(scope="session")
def site():
    """Pixie, built once with the test key (out/build)."""
    return build(OUT, KEYS)


class Net:
    """Node A and node B (peers of one gateway), each with its own browser context."""

    def __init__(self, browser, site, root: pathlib.Path):
        self.root = root
        self.site = site
        self.cluster = Cluster(root / "nodes", peers=2).start()
        self.a, self.b = self.cluster.nodes[1], self.cluster.nodes[2]
        for node in (self.a, self.b):
            site.publish(node)
        self.contexts = {}
        for name in ("a", "b"):
            ctx = browser.new_context(viewport={"width": 1280, "height": 900})
            ctx.add_init_script(COPY_SPY)
            self.contexts[name] = ctx
        self.pages: list[Page] = []
        self.images = root / "images"

    def node(self, who: str):
        return self.a if who == "a" else self.b

    def pixie(self, who: str, hash: str = "") -> Pixie:
        """Pixie on node `who` ("a" or "b"), opened and ready."""
        p = Pixie(self.contexts[who], self.node(who), self.site.key, f"pixie-{who}")
        self.pages.append(p)
        return p.open(hash)

    def page(self, who: str, key: str, hash: str = "", name: str = "page") -> Page:
        """Web app `key` on node `who` (an image or an album page)."""
        p = Page(self.contexts[who], self.node(who), f"{name}-{who}")
        self.pages.append(p)
        return p.goto(key, hash)

    def dump(self, where: pathlib.Path):
        where.mkdir(parents=True, exist_ok=True)
        for i, p in enumerate(self.pages):
            stem = where / f"{i:02d}-{p.name}"
            try:
                p.page.screenshot(path=str(stem) + ".png", full_page=True)
            except Exception as e:  # a closed page
                (stem.with_suffix(".screenshot-error.txt")).write_text(str(e))
            try:
                (stem.with_suffix(".text.txt")).write_text(p.text())
            except Exception:
                pass
            (stem.with_suffix(".console.txt")).write_text("\n".join(p.console))
            try:
                (stem.with_suffix(".url.txt")).write_text("\n".join([p.page.url, *[f.url for f in p.page.frames]]))
            except Exception:
                pass
        (where / "node-errors.txt").write_text("\n".join(self.cluster.errors()))

    def close(self):
        for ctx in self.contexts.values():
            ctx.close()
        self.cluster.stop()


@pytest.fixture(scope="module")
def net(request, browser, site):
    name = request.module.__name__.split(".")[-1].removeprefix("test_")
    n = Net(browser, site, OUT / name)
    request.module.net_ref = n
    try:
        yield n
    finally:
        n.dump(OUT / name / "final")
        n.close()


@pytest.hookimpl(wrapper=True, tryfirst=True)
def pytest_runtest_makereport(item, call):
    rep = yield
    if rep.when == "call" and rep.failed:
        n = getattr(item.module, "net_ref", None)
        if n is not None:
            where = OUT / item.module.__name__.split(".")[-1].removeprefix("test_") / item.name
            n.dump(where)
            rep.sections.append(("node-tests", f"pages, consoles, screenshots and node errors in {where}"))
    return rep
