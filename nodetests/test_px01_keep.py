"""PX-01, "Keep this image" for people who view it
(tasks/PX-01-keep-alive-for-viewers.md), on two real nodes:

- node A shares a public image; node B opens its page (the image comes over the
  network), presses "Keep on your node", lands in B's Pixie through the shell,
  which asks first; after "Keep it" the image is in B's list as kept;
- the same link again says "Already kept"; A's own image says "one of your own";
- a key that isn't a Pixie image is refused with a message.
"""
from harness.images import write_pngs
from harness.pixie import Page, wait_for

state = {}


def test_keep_an_image_from_another_node(net):
    a = net.pixie("a")
    [png] = write_pngs(net.images, "keep", 1, seed=11)
    key = a.share_one(png)["key"]
    state["key"] = key

    # node B opens the image's page: the image comes from the network, and the view is counted
    v = net.page("b", key, name="viewer")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image on node B", timeout=180)
    v.wait_text(r"\d+ views?", timeout=120)

    # "Keep on your node" goes through the shell to B's Pixie, which asks first
    v.app.locator("#keep-link").click()
    v.follow(net.site.key)
    v.wait_text(r"Keep this image on your node\?", timeout=180)
    v.app.locator("#keep-yes").click()
    v.wait_text(r"Kept\. Your node hosts this image")

    # in B's list, as kept
    entry = wait_for(lambda: next((e for e in v.frame.evaluate("listUploads()") if e["key"] == key), None), "the kept entry")
    assert entry["info"].get("k") == 1 and entry["info"].get("f"), entry
    card = v.app.locator("#uploads > li").filter(has=v.app.locator(f'a[href^="/v1/contract/web/{key}/"]'))
    card.get_by_text("Kept").wait_for(timeout=30_000)


def test_the_same_link_again_says_already_kept(net):
    b = net.pixie("b", f"#keep={state['key']}")
    b.wait_text(r"Already kept", timeout=180)


def test_your_own_image_is_one_of_your_own(net):
    a = net.pixie("a", f"#keep={state['key']}")
    a.wait_text(r"This is one of your own images", timeout=180)


def test_a_key_that_isnt_a_pixie_image_is_refused(net):
    # Pixie's own key: a real contract on the node, but a web app, not an image
    b = net.pixie("b", f"#keep={net.site.key}")
    b.wait_text(r"This isn't a public Pixie image this version of Pixie knows", timeout=180)
    assert not b.app.locator("#keep-yes").is_visible()
