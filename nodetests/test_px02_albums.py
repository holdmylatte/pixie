"""PX-02, albums (tasks/PX-02-albums.md), on two real nodes:

- node A makes a public album of three images; node B opens it and sees them;
  A adds a fourth; B, after reloading, shows four (the task's acceptance check);
- on B, "Open its page" goes through B's Pixie (which checks the key) to the
  image's own page;
- an encrypted album: B opens its secret link and sees the decrypted images, and
  opens one of them through Pixie with its key;
- "One album" in the queue: the shared images become an album B can open.
"""
from playwright.sync_api import expect

from harness.images import write_pngs
from harness.pixie import album_link, next_app, wait_for

state = {}


def reload_until(page, count: int, selector="#grid img", timeout=300, every=10):
    """Reloads `page` until `count` images matching `selector` have loaded."""
    def ok():
        if page.images_loaded(selector) >= count:
            return True
        page.page.reload()
        page.app = page.page.frame_locator("iframe#app")
        wait_for(lambda: page.images_loaded(selector) >= 1, "images after a reload", timeout=120)
        return page.images_loaded(selector) >= count
    return wait_for(ok, f"{count} images on {page.name}", timeout=timeout, every=every)


def test_public_album_seen_on_another_node(net):
    a = state["a"] = net.pixie("a")
    rows = a.share_batch(write_pngs(net.images, "album", 3, seed=21))
    keys = [r["key"] for r in rows]
    assert all(r["state"] == "shared" for r in rows), rows
    a.clear_batch()
    album = a.new_album("Holiday", keys)
    assert album["info"]["c"] == 3 and not album["secret"], album
    state["album"] = album

    v = state["view"] = net.page("b", album["key"], name="album")
    wait_for(lambda: v.images_loaded("#grid img") == 3, "three images on node B", timeout=240)
    expect(v.app.locator("h1")).to_have_text("Holiday")
    expect(v.app.locator("#count")).to_have_text("3 images")


def test_a_fourth_image_shows_on_the_other_node_after_reloading(net):
    a = state["a"]
    [png] = write_pngs(net.images, "fourth", 1, seed=22)
    fourth = a.share_one(png)["key"]
    a.edit_album_add(state["album"]["key"], [fourth])
    assert a.entry(state["album"]["key"])["info"]["c"] == 4

    v = state["view"]
    reload_until(v, 4)
    expect(v.app.locator("#count")).to_have_text("4 images")


def test_open_its_page_goes_through_pixie(net):
    v = state["view"]
    v.app.locator("#grid > li button").first.click()
    expect(v.app.locator("#box")).to_be_visible()
    v.app.locator("#box-open").click()
    # B's Pixie checks the key (#open=), then sends the tab on to the image's page
    v.follow(net.site.key)
    image_key = next_app(v, net.site.key, "the image's page")
    assert image_key in {e["key"] for e in state["a"].entries()}, "an image of the album"
    v.follow(image_key)
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image on its own page", timeout=120)


def test_encrypted_album_on_another_node(net):
    a = state["a"]
    rows = a.share_batch(write_pngs(net.images, "private", 2, seed=31), encrypt=True)
    assert all(r["state"] == "shared" and r["secret"] for r in rows), rows
    a.clear_batch()
    album = a.new_album("Private", [r["key"] for r in rows], encrypted=True)
    assert album["secret"] and album["info"].get("e") == 1, album
    a.set_encrypt(False)

    v = net.page("b", album["key"], album_link(album), name="sealed-album")
    wait_for(lambda: v.images_loaded("#grid img") == 2, "two decrypted images on node B", timeout=240)
    expect(v.app.locator("#count")).to_have_text("2 images · encrypted")
    srcs = v.frame.evaluate("[...document.querySelectorAll('#grid img')].map((i) => i.src)")
    assert all(s.startswith("blob:") for s in srcs), srcs

    # one of them, through Pixie, with its key: the encrypted image's own page decrypts it
    v.app.locator("#grid > li button").first.click()
    v.app.locator("#box-open").click()
    v.follow(net.site.key)
    image_key = next_app(v, net.site.key, "the encrypted image's page")
    v.follow(image_key)
    wait_for(lambda: v.images_loaded("#img") == 1, "the decrypted image on its own page", timeout=120)
    assert "#k=" in v.page.url


def test_one_album_from_the_queue(net):
    a = state["a"]
    rows = a.share_batch(write_pngs(net.images, "queue", 2, seed=41), album_title="From the queue")
    assert all(r["state"] == "shared" for r in rows), rows
    made = a.batch_album()
    assert made and made["items"] == 2 and not made["secret"], made
    v = net.page("b", made["key"], name="queue-album")
    wait_for(lambda: v.images_loaded("#grid img") == 2, "the queue's album on node B", timeout=240)
    expect(v.app.locator("h1")).to_have_text("From the queue")
