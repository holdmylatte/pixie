"""PX-04, captions and alt text (tasks/PX-04-captions-and-alt-text.md), on two
real nodes:

- a captioned public image, opened on node B, shows its caption under the image
  and uses it as alt; markup, quotes, emoji and right-to-left text come out as
  text (nothing in it runs);
- an image without one keeps the default alt and shows no caption;
- an encrypted image's caption (inside the encryption) shows once it's decrypted
  on B;
- captions typed per row in the queue go with each image, and an encrypted
  album shows them in its lightbox;
- a caption over 280 bytes is refused before anything is sent.
"""
from playwright.sync_api import expect

from harness.images import write_pngs
from harness.pixie import album_link, wait_for

NASTY = '<img src=x onerror="window.__pwned=1">"Sea" & <b>sun</b> ☀️🌊 שלום עולם'
DEFAULT_ALT = "Image shared with Pixie"
state = {}


def test_public_caption_on_another_node(net):
    a = state["a"] = net.pixie("a")
    [png] = write_pngs(net.images, "captioned", 1, seed=51)
    key = a.share_one(png, caption=NASTY)["key"]
    expect(a.app.locator("#caption")).to_have_value("")  # cleared for the next image

    v = net.page("b", key, name="viewer")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image on node B", timeout=180)
    expect(v.app.locator(".caption")).to_have_text(NASTY)
    expect(v.app.locator(".frame img")).to_have_attribute("alt", NASTY)
    assert v.frame.evaluate("window.__pwned === undefined && !document.querySelector('.caption b, .caption img')"), "the caption is text"
    assert v.frame.evaluate("document.querySelector('.caption').dir") == "auto"


def test_no_caption_keeps_the_default_alt(net):
    a = state["a"]
    [png] = write_pngs(net.images, "plain", 1, seed=52)
    key = a.share_one(png)["key"]
    v = net.page("a", key, name="plain-viewer")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image", timeout=120)
    expect(v.app.locator(".frame img")).to_have_attribute("alt", DEFAULT_ALT)
    expect(v.app.locator(".caption")).to_be_hidden()


def test_encrypted_caption_on_another_node(net):
    a = state["a"]
    [png] = write_pngs(net.images, "secret", 1, seed=53)
    shared = a.share_one(png, encrypt=True, caption="Only for you · לך בלבד")
    a.set_encrypt(False)
    v = net.page("b", shared["key"], f"#k={shared['secret']}", name="sealed-viewer")
    wait_for(lambda: v.images_loaded("#img") == 1, "the decrypted image on node B", timeout=180)
    expect(v.app.locator("#caption")).to_have_text("Only for you · לך בלבד")
    expect(v.app.locator("#img")).to_have_attribute("alt", "Only for you · לך בלבד")


def test_queue_captions_and_an_encrypted_album(net):
    a = state["a"]
    captions = ["First <one>", "Second & \"last\""]
    rows = a.share_batch(write_pngs(net.images, "cap-queue", 2, seed=54), encrypt=True, captions=captions)
    assert [r["state"] for r in rows] == ["shared", "shared"], rows
    assert [r["caption"] for r in rows] == captions, rows
    expect(a.app.locator("#batch-list > li").nth(1).locator(".said")).to_have_text(captions[1])
    a.clear_batch()
    album = a.new_album("Captioned", [r["key"] for r in rows], encrypted=True)
    a.set_encrypt(False)

    v = net.page("b", album["key"], album_link(album), name="captioned-album")
    wait_for(lambda: v.images_loaded("#grid img") == 2, "two decrypted images on node B", timeout=240)
    # the album keeps the order images were picked in, not the queue's: check both, either way round
    v.app.locator("#grid > li button").first.click()
    first = v.app.locator("#box-caption").inner_text()
    assert first in captions, first
    expect(v.app.locator("#box-img")).to_have_attribute("alt", first)
    v.app.locator("#box-next").click()
    [other] = [c for c in captions if c != first]
    expect(v.app.locator("#box-caption")).to_have_text(other)


def test_a_caption_too_long_is_refused(net):
    a = state["a"]
    before = len(a.entries())
    [png] = write_pngs(net.images, "long", 1, seed=55)
    a.share_one(png, caption="é" * 141, expect_shared=False)  # 141 characters, 282 bytes
    a.wait_status(r"Couldn't share: a caption can be at most 280 bytes")
    expect(a.app.locator("#caption")).to_have_attribute("aria-invalid", "true")
    assert len(a.entries()) == before, "nothing saved"
