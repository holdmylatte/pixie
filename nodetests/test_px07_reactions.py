"""PX-07, reactions (tasks/PX-07-comments-and-reactions.md), on two real nodes,
with the node's memory of each image (src/memory.zig):

- node A shares a public image; its page shows six reactions, none counted, and
  one view; a reload counts no second view (the node remembers);
- A reacts with ❤️; after a reload it's still A's (pressed) and counted once, so
  reloading doesn't let A give it again; clicking it takes it back, which a
  reload shows too;
- node B sees A's ❤️ and reacts with ❤️ and 🔥, then takes 🔥 back; after
  reloading both nodes see ❤️ 2 and nothing else;
- an image shared with "Reactions" off has none (even its page doesn't offer
  them); an encrypted image's page has none.
"""
from playwright.sync_api import expect

from harness.images import write_pngs
from harness.pixie import wait_for

REACTIONS = ["❤️", "👍", "😂", "😮", "😢", "🔥"]
state = {}


def counts(v) -> list[str]:
    """The number on each reaction button ("" for none)."""
    return v.frame.evaluate("[...document.querySelectorAll('#reactions .reaction .n')].map((n) => n.textContent)")


def ready(v):
    """Waits for the image and the reactions (and the node's memory: buttons render after it answers)."""
    wait_for(lambda: v.images_loaded(".frame img") == 1, f"the image on {v.name}", timeout=180)
    expect(v.app.locator("#reactions")).to_be_visible(timeout=120_000)
    expect(v.app.locator("#views")).to_be_visible(timeout=120_000)
    return v


def reload(v):
    v.page.reload()
    v.app = v.page.frame_locator("iframe#app")
    return ready(v)


def reaction(v, emoji):
    return v.app.locator("#reactions .reaction").nth(REACTIONS.index(emoji))


def settled(v, emoji):
    """Waits until a click on this reaction has gone out (the button isn't busy)."""
    expect(reaction(v, emoji)).to_have_attribute("aria-busy", "false", timeout=60_000)


def test_views_and_reactions_are_remembered_on_reload(net):
    a = net.pixie("a")
    [png] = write_pngs(net.images, "react", 1, seed=71)
    key = state["key"] = a.share_one(png)["key"]
    v = state["va"] = ready(net.page("a", key, name="viewer-a"))
    assert counts(v) == [""] * 6, counts(v)
    expect(v.app.locator("#views")).to_contain_text("1 view")
    reload(v)
    expect(v.app.locator("#views")).to_contain_text("1 view")  # the node counted it already

    heart = reaction(v, "❤️")
    heart.click()
    settled(v, "❤️")
    expect(heart).to_have_attribute("aria-pressed", "true")
    expect(heart.locator(".n")).to_have_text("1")
    reload(v)
    heart = reaction(v, "❤️")
    expect(heart).to_have_attribute("aria-pressed", "true", timeout=30_000)  # still A's after a reload
    expect(heart.locator(".n")).to_have_text("1")  # and not given twice


def test_a_reaction_can_be_taken_back(net):
    v = state["va"]
    heart = reaction(v, "❤️")
    heart.click()  # it's A's: this takes it back
    settled(v, "❤️")
    expect(heart).to_have_attribute("aria-pressed", "false")
    expect(heart.locator(".n")).to_have_text("")
    reload(v)
    expect(reaction(v, "❤️")).to_have_attribute("aria-pressed", "false")
    wait_for(lambda: counts(v)[0] == "" or reload(v) and False, "❤️ taken back after reloading", timeout=120, every=5)
    # and given again (a new secret)
    reaction(v, "❤️").click()
    settled(v, "❤️")
    expect(reaction(v, "❤️").locator(".n")).to_have_text("1")


def test_another_node_reacts_and_takes_one_back(net):
    v = state["vb"] = ready(net.page("b", state["key"], name="viewer-b"))
    wait_for(lambda: counts(v)[0] == "1" or reload(v) and False, "A's ❤️ on node B", timeout=180, every=5)
    reaction(v, "❤️").click()
    settled(v, "❤️")
    reaction(v, "🔥").click()
    settled(v, "🔥")
    expect(reaction(v, "❤️").locator(".n")).to_have_text("2")
    expect(reaction(v, "🔥").locator(".n")).to_have_text("1")
    reaction(v, "🔥").click()  # taken back
    settled(v, "🔥")
    expect(reaction(v, "🔥").locator(".n")).to_have_text("")


def test_both_see_the_total_after_reloading(net):
    for who in ("a", "b"):
        v = state[f"v{who}"]

        def total():
            reload(v)
            return counts(v) == ["2", "", "", "", "", ""]

        wait_for(total, f"❤️ 2 and nothing else on node {who}", timeout=240, every=5)
        expect(reaction(v, "❤️")).to_have_attribute("aria-pressed", "true")  # each node's own ❤️
        expect(reaction(v, "🔥")).to_have_attribute("aria-pressed", "false")


def test_reactions_turned_off(net):
    a = net.pixie("a")
    switch = a.app.locator("label").filter(has=a.app.locator("#reactions"))
    switch.click()
    expect(a.app.locator("#reactions")).not_to_be_checked()
    [png] = write_pngs(net.images, "no-reactions", 1, seed=73)
    key = a.share_one(png)["key"]
    switch.click()  # back on, for whatever runs next
    v = net.page("a", key, name="no-reactions")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the image", timeout=120)
    expect(v.app.locator("#views")).to_be_visible(timeout=120_000)  # the page's network part ran
    assert v.frame.evaluate("REACTIONS_ON === false && document.getElementById('reactions').hidden")


def test_no_reactions_on_an_encrypted_image(net):
    a = net.pixie("a")
    a.set_encrypt(True)
    expect(a.app.locator("#reactions-opt")).to_be_hidden()  # no switch for encrypted images
    [png] = write_pngs(net.images, "react-secret", 1, seed=72)
    shared = a.share_one(png, encrypt=True)
    a.set_encrypt(False)
    v = net.page("a", shared["key"], f"#k={shared['secret']}", name="sealed")
    wait_for(lambda: v.images_loaded("#img") == 1, "the decrypted image", timeout=120)
    assert v.frame.evaluate("document.querySelector('.reaction') === null")
