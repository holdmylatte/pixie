"""Drivers for Pixie's pages on a node: the uploader (Pixie itself), a public or
encrypted image page, and an album page.

The node serves every site as a shell page with the app in a sandboxed iframe
(`iframe#app`, loaded from `…/?__sandbox=1`); everything here acts in that
frame, mostly as a person would (file picker, buttons, links). Keys and list
entries are read from the page's own globals (`batch`, `listUploads()`), since a
test needs the exact keys to look on the other node.
"""
import re
import time

from playwright.sync_api import expect

# Every frame: keep what a page copies. Pixie copies with execCommand("copy")
# first (pixieCopy / legacyCopy), from a focused textarea.
COPY_SPY = """
(() => {
  window.__copied = [];
  const orig = Document.prototype.execCommand;
  Document.prototype.execCommand = function (cmd, ...rest) {
    if (cmd === "copy") {
      const el = document.activeElement;
      window.__copied.push(el && "value" in el ? el.value : String(document.getSelection()));
      return true;
    }
    return orig.call(this, cmd, ...rest);
  };
})();
"""


def app_frame(page, key: str, timeout=90):
    """The sandboxed frame of the web app with contract key `key` (once it has loaded)."""
    deadline = time.time() + timeout
    while True:
        for f in page.frames:
            if "__sandbox=1" in f.url and f"/{key}/" in f.url:
                return f
        if time.time() > deadline:
            raise AssertionError(f"no app frame for {key}; frames: {[f.url for f in page.frames]}")
        page.wait_for_timeout(250)  # not time.sleep: see wait_for


def wait_for(fn, what: str, timeout=60, every=0.5, page=None):
    """Polls `fn()` until it returns something truthy; returns it.

    With `page`, waits with page.wait_for_timeout: Playwright's sync API handles the
    browser's events (navigations, new frames) only during its own calls, so
    page.url and page.frames stay as they were while Python sleeps."""
    deadline = time.time() + timeout
    while True:
        got = fn()
        if got:
            return got
        if time.time() > deadline:
            raise AssertionError(f"timed out after {timeout} s waiting for {what}")
        if page is not None:
            page.wait_for_timeout(every * 1000)
        else:
            time.sleep(every)


class Page:
    """A browser page on one node, with its console kept for the report."""

    def __init__(self, context, node, name: str):
        self.page = context.new_page()
        self.node, self.name = node, name
        self.console = []
        self.page.on("console", lambda m: self.console.append(f"[{m.type}] {m.text}"))
        self.page.on("pageerror", lambda e: self.console.append(f"[pageerror] {e}"))

    def goto(self, key: str, hash: str = ""):
        self.page.goto(self.node.site_url(key) + hash)
        self.key = key
        self.app = self.page.frame_locator("iframe#app")
        return self

    @property
    def frame(self):
        return app_frame(self.page, self.key)

    def text(self) -> str:
        return self.app.locator("body").inner_text()

    def wait_text(self, pattern: str, timeout=60) -> re.Match:
        rx = re.compile(pattern)
        last = ""

        def found():
            nonlocal last
            last = self.text()
            return rx.search(last)

        try:
            return wait_for(found, f"/{pattern}/ on {self.name}", timeout)
        except AssertionError:
            raise AssertionError(f"{self.name}: no /{pattern}/ after {timeout} s. Page text:\n{last[:3000]}")

    def follow(self, key: str, timeout=90):
        """After a link through the shell (navigate): the tab is now web app `key`."""
        self.page.wait_for_url(re.compile(re.escape(f"/v1/contract/web/{key}/")), timeout=timeout * 1000)
        self.key = key
        self.app = self.page.frame_locator("iframe#app")
        app_frame(self.page, key, timeout)
        return self

    def copied(self):
        return self.frame.evaluate("window.__copied?.at(-1) ?? null")

    def images_loaded(self, selector: str) -> int:
        """How many of the images matching `selector` have loaded (decoded, with a size)."""
        return self.frame.evaluate(
            "s => [...document.querySelectorAll(s)].filter((i) => i.complete && i.naturalWidth > 0).length", selector)


class Pixie(Page):
    """Pixie's own page (the uploader and the list)."""

    def __init__(self, context, node, site_key: str, name: str):
        super().__init__(context, node, name)
        self.site_key = site_key

    def open(self, hash: str = ""):
        self.goto(self.site_key, hash)
        # ready: connected, and the uploads and albums delegates answered
        expect(self.app.locator("#list-tools")).to_be_visible(timeout=120_000)
        expect(self.app.locator("#new-album")).to_be_visible(timeout=30_000)
        return self

    def status(self) -> str:
        return self.app.locator("#status").inner_text()

    def wait_status(self, pattern: str, timeout=180) -> re.Match:
        rx = re.compile(pattern)
        last = ""

        def found():
            nonlocal last
            last = self.status()
            return rx.search(last)

        try:
            return wait_for(found, f"status /{pattern}/", timeout)
        except AssertionError:
            raise AssertionError(f"{self.name}: status not /{pattern}/ after {timeout} s; it says {last!r}")

    def set_encrypt(self, on: bool):
        self.app.locator("#encrypt").set_checked(on)

    def choose(self, paths):
        self.app.locator("#file").set_input_files([str(p) for p in paths])

    # ---- sharing ----

    def share_one(self, path, encrypt=False, caption: str | None = None, expect_shared=True) -> dict | None:
        """One image, as before PX-03: the preview, then Share (with `caption` typed in
        first). Returns {key, secret, link}; None without `expect_shared`."""
        self.set_encrypt(encrypt)
        self.choose([path])
        expect(self.app.locator("#preview")).to_be_visible(timeout=60_000)
        expect(self.app.locator("#upload")).to_be_enabled(timeout=60_000)
        if caption is not None:
            self.app.locator("#caption").fill(caption)
        self.app.locator("#upload").click()
        if not expect_shared:
            return None
        self.wait_status(r"^Shared\.")
        expect(self.app.locator("#result")).to_be_visible()
        link = self.app.locator("#result-page").input_value()
        m = re.search(r"#k=([A-Za-z0-9_-]{43})$", link)
        return {"key": self.app.locator("#result-key").input_value(), "secret": m.group(1) if m else None, "link": link}

    def share_batch(self, paths, encrypt=False, album_title: str | None = None, captions: list[str] | None = None) -> list[dict]:
        """Several images through the queue ("Share all"); with `album_title`, "One album" on;
        `captions` typed into the rows, in order. Returns the queue's rows: {name, state, error, key, secret}."""
        self.set_encrypt(encrypt)
        self.choose(paths)
        expect(self.app.locator("#batch")).to_be_visible(timeout=30_000)
        if album_title is not None:
            self.app.locator("label").filter(has=self.app.locator("#batch-album")).click()
            self.app.locator("#batch-album-title").fill(album_title)
        self.wait_status(r"Ready to share", timeout=120)
        for i, caption in enumerate(captions or []):
            self.app.locator("#batch-list > li").nth(i).locator(".caption-input").fill(caption)
        self.app.locator("#batch-share").click()
        self.wait_status(r"Shared \d+ of \d+")
        if album_title is not None:
            self.wait_status(r"Album made")
        return self.rows()

    def rows(self) -> list[dict]:
        return self.frame.evaluate("""batch.map((r) => ({ name: r.file.name, state: r.state, error: r.error,
            key: r.result?.key ?? null, secret: r.result?.secret ?? null, confirmed: r.result?.confirmed ?? null,
            caption: r.result?.caption ?? null }))""")

    def batch_album(self) -> dict | None:
        return self.frame.evaluate("batchAlbum && { key: batchAlbum.ed.key, secret: batchAlbum.ed.secret, items: batchAlbum.ed.items.length }")

    def clear_batch(self):
        self.app.locator("#batch-clear").click()
        expect(self.app.locator("#batch")).to_be_hidden()

    # ---- the list ----

    def entries(self) -> list[dict]:
        """The list, as the page reads it: {key, secret, info, sealed}."""
        return self.frame.evaluate("listUploads()")

    def entry(self, key: str) -> dict | None:
        return next((e for e in self.entries() if e["key"] == key), None)

    def card(self, key: str):
        """The list card whose thumbnail links to `key`."""
        return self.app.locator("#uploads > li").filter(has=self.app.locator(f'a[href^="/v1/contract/web/{key}/"]'))

    def refresh_list(self):
        self.frame.evaluate("refreshUploads()")

    # ---- albums ----

    def pick(self, keys):
        self.app.locator("#album-pick").click()
        expect(self.app.locator("#pick-bar")).to_be_visible()
        for k in keys:
            self.card(k).get_by_role("button", name="Pick").click()
        self.app.locator("#pick-done").click()
        expect(self.app.locator("#pick-bar")).to_be_hidden()

    def new_album(self, title: str, keys, encrypted=False) -> dict:
        """New album: title, kind, images picked from the list. Returns its list entry."""
        self.app.locator("#new-album").click()
        expect(self.app.locator("#album")).to_be_visible()
        self.app.locator("#album-title").fill(title)
        if encrypted:
            self.app.locator("label.choice").filter(has_text="Encrypted").click()
        self.pick(keys)
        self.app.locator("#album-save").click()
        self.wait_status(r"^Album created")
        return wait_for(lambda: next((e for e in self.entries() if e["info"].get("a") and e["info"].get("n") == title), None), f"album {title!r} in the list")

    def edit_album_add(self, album_key: str, keys):
        """Edit: add images from the list, then save (the next version)."""
        self.card(album_key).get_by_role("button", name="Edit album").click()
        expect(self.app.locator("#album")).to_be_visible(timeout=60_000)
        self.pick(keys)
        self.app.locator("#album-save").click()
        self.wait_status(r"^Album saved")


def web_app_key(url: str) -> str:
    """The contract key of the web app at `url` (…/v1/contract/web/<key>/…)."""
    return url.split("/v1/contract/web/")[1].split("/")[0]


def next_app(page: "Page", leaving: str, what: str, timeout=180) -> str:
    """Waits until the tab has moved on from web app `leaving`; returns the new app's key."""
    try:
        return wait_for(lambda: (k := web_app_key(page.page.url)) != leaving and k, what, timeout, page=page.page)
    except AssertionError as e:
        raise AssertionError(f"{e}; the tab is at {page.page.url}; frames: {[f.url for f in page.page.frames]}")


def album_link(entry: dict) -> str:
    """The fragment an album's link needs: #k=<secret> for an encrypted one."""
    return f"#k={entry['secret']}" if entry.get("secret") else ""
