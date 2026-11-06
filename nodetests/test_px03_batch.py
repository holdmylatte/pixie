"""PX-03, share several images at once (tasks/PX-03-share-several-at-once.md), on
a real node:

- five files at once, one of them not an image: its row says why, the other four
  are shared, each with its own links and list entry, and each opens on the node;
- "Copy all links" copies one page link per line;
- a single image works as before (preview, Share, the result card).
"""
from playwright.sync_api import expect

from harness.images import write_not_an_image, write_pngs
from harness.pixie import wait_for

state = {}


def test_five_at_once_one_not_an_image(net):
    a = state["a"] = net.pixie("a")
    files = write_pngs(net.images, "batch", 4, seed=3) + [write_not_an_image(net.images)]
    rows = a.share_batch(files)

    shared = [r for r in rows if r["state"] == "shared"]
    failed = [r for r in rows if r["state"] == "failed"]
    assert len(shared) == 4, rows
    assert all(r["confirmed"] for r in shared), rows
    assert len({r["key"] for r in shared}) == 4, "every image gets its own key"
    assert len(failed) == 1 and failed[0]["name"] == "not-an-image.png", rows
    assert "doesn't look like an image" in failed[0]["error"], failed[0]
    # "Share all" after preparing: the file that isn't an image had already failed, so the run is 4 of 4
    assert a.status().startswith("Shared 4 of 4."), a.status()

    # each shared row has its links; the one that failed says why and offers "Try again"
    for r in shared:
        row = a.app.locator("#batch-list > li").filter(has_text=r["name"])
        for label in ("Page", "Raw", "Key"):
            expect(row.get_by_role("button", name=label)).to_be_visible()
    bad = a.app.locator("#batch-list > li").filter(has_text="not-an-image.png")
    expect(bad).to_contain_text("doesn't look like an image")
    expect(bad.get_by_role("button", name="Try again")).to_be_visible()

    # each in the list, as an image of its own
    listed = {e["key"]: e for e in a.entries()}
    for r in shared:
        assert r["key"] in listed and listed[r["key"]]["info"].get("f"), r
        assert not listed[r["key"]]["info"].get("p"), "confirmed, not pending"
    state["shared"] = shared


def test_shared_images_open_on_the_node(net):
    for r in state["shared"]:
        v = net.page("a", r["key"], name="viewer")
        wait_for(lambda: v.images_loaded(".frame img") == 1, f"image {r['name']} on its page", timeout=120)
        v.page.close()


def test_copy_all_links(net):
    a = state["a"]
    a.app.locator("#batch-copy").click()
    copied = wait_for(a.copied, "a copy")
    lines = copied.split("\n")
    want = {f"{a.node.base}/v1/contract/web/{r['key']}/" for r in state["shared"]}
    assert set(lines) == want, lines


def test_one_image_works_as_before(net):
    a = state["a"]
    a.clear_batch()
    [png] = write_pngs(net.images, "single", 1, seed=4)
    shared = a.share_one(png)
    assert not a.app.locator("#batch").is_visible(), "one image doesn't open the queue"
    expect(a.app.locator("#result-title")).to_have_text("Shared")
    assert a.entry(shared["key"]), "in the list"
    v = net.page("a", shared["key"], name="viewer")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image on its page", timeout=120)
