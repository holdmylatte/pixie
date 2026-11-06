"""PX-06, crop, rotate and resize before sharing
(tasks/PX-06-crop-rotate-resize.md), on a real node, with a test image in four
colored quadrants (red, green / blue, white) so the pixels show which way it
turned and what was cut:

- rotate right, crop the top half with the keyboard: the prepared image is the
  right size and color, and once shared its page and metadata say the same size;
- a 1:1 crop dragged with the mouse is square;
- the size choice: 2048 px (the default), 1280 px, full size;
- Escape puts the crop back; Reset undoes everything;
- with "Keep the original file" on, the tools are disabled with a reason, and
  turning it on drops the edits;
- an edited image keeps its edits when more files join it in the queue.
"""
import re

from playwright.sync_api import expect

from harness.images import write_pngs, write_quadrants
from harness.pixie import wait_for

state = {}

# The color at (fx, fy), fractions of the prepared image, decoded from the bytes that will be shared.
SAMPLE = """async ([fx, fy]) => {
  const bm = await createImageBitmap(new Blob([prepared.bytes], { type: prepared.mime }));
  const c = document.createElement("canvas");
  c.width = bm.width; c.height = bm.height;
  const ctx = c.getContext("2d");
  ctx.drawImage(bm, 0, 0);
  return [...ctx.getImageData(Math.floor(fx * bm.width), Math.floor(fy * bm.height), 1, 1).data.slice(0, 3)];
}"""


def color(rgb) -> str:
    names = {"red": (255, 0, 0), "green": (0, 200, 0), "blue": (0, 0, 255), "white": (255, 255, 255)}
    return min(names, key=lambda n: sum((a - b) ** 2 for a, b in zip(rgb, names[n])))


def ready(a):
    """Waits for the image to be prepared (Share enabled) and returns {width, height, note}."""
    expect(a.app.locator("#upload")).to_be_enabled(timeout=60_000)
    return a.frame.evaluate("({ width: prepared.width, height: prepared.height, note: prepared.note })")


def pick(a, path):
    a.set_encrypt(False)
    a.choose([path])
    expect(a.app.locator("#preview")).to_be_visible(timeout=60_000)
    return ready(a)


def test_rotate_and_crop_with_the_keyboard(net):
    a = state["a"] = net.pixie("a")
    img = write_quadrants(net.images, "quad.png", 300, 200)
    assert pick(a, img)["width"] == 300

    a.app.locator("#rotate-right").click()
    p = ready(a)
    assert (p["width"], p["height"]) == (200, 300), p
    # turned clockwise: blue top-left, red top-right, white bottom-left, green bottom-right
    assert [color(a.frame.evaluate(SAMPLE, xy)) for xy in ([.25, .25], [.75, .25], [.25, .75], [.75, .75])] == ["blue", "red", "white", "green"]

    a.app.locator("#crop-toggle").click()
    expect(a.app.locator("#crop")).to_be_visible()
    expect(a.app.locator("#upload")).to_be_disabled()  # until the crop is done
    box = a.app.locator("#crop-box")
    expect(box).to_be_focused()
    for _ in range(50):
        box.press("Shift+ArrowUp")  # the bottom edge up: the top half
    box.press("Enter")
    p = ready(a)
    assert (p["width"], p["height"]) == (200, 150), p
    assert "Edited (rotated, cropped)" in p["note"], p
    assert [color(a.frame.evaluate(SAMPLE, xy)) for xy in ([.25, .5], [.75, .5])] == ["blue", "red"]

    a.app.locator("#upload").click()
    a.wait_status(r"^Shared\.")
    key = a.app.locator("#result-key").input_value()
    v = net.page("a", key, name="viewer")
    wait_for(lambda: v.images_loaded(".frame img") == 1, "the edited image on its page", timeout=120)
    expect(v.app.locator(".chips")).to_contain_text("200 × 150")
    assert v.frame.evaluate("[document.querySelector('.frame img').naturalWidth, document.querySelector('.frame img').naturalHeight]") == [200, 150]
    v.page.close()


def test_square_crop_with_the_mouse(net):
    a = state["a"]
    pick(a, write_quadrants(net.images, "quad2.png", 400, 240))
    a.app.locator("#crop-toggle").click()
    a.app.locator("#ratios").get_by_role("radio", name="1:1").click()
    handle = a.app.locator('#crop-box .h[data-h="se"]')
    b = handle.bounding_box()
    a.page.mouse.move(b["x"] + b["width"] / 2, b["y"] + b["height"] / 2)
    a.page.mouse.down()
    a.page.mouse.move(b["x"] - 60, b["y"] - 60, steps=8)
    a.page.mouse.up()
    a.app.locator("#crop-toggle").click()  # Done
    p = ready(a)
    assert abs(p["width"] - p["height"]) <= 1 and p["width"] < 240, p


def test_escape_and_reset(net):
    a = state["a"]
    before = ready(a)
    a.app.locator("#crop-toggle").click()
    box = a.app.locator("#crop-box")
    for _ in range(10):
        box.press("Shift+ArrowLeft")
    box.press("Escape")
    assert ready(a)["width"] == before["width"], "Escape keeps the crop as it was"
    a.app.locator("#edit-reset").click()
    p = ready(a)
    assert (p["width"], p["height"]) == (400, 240) and "Edited" not in p["note"], p
    expect(a.app.locator("#edit-reset")).to_be_disabled()


def test_sizes(net):
    a = state["a"]
    pick(a, write_quadrants(net.images, "wide.png", 3000, 1000))
    p = ready(a)
    assert (p["width"], p["height"]) == (2048, 683), p
    sizes = a.app.locator("#sizes")
    sizes.get_by_role("radio", name="1280 px").click()
    p = ready(a)
    assert (p["width"], p["height"]) == (1280, 427) and "1280 px" in p["note"], p
    sizes.get_by_role("radio", name="Full").click()
    p = ready(a)
    assert (p["width"], p["height"]) == (3000, 1000) and "full size" in p["note"], p


def test_keep_the_original_disables_the_tools(net):
    a = state["a"]
    a.app.locator("#rotate-right").click()
    ready(a)
    a.app.locator("label").filter(has=a.app.locator("#original")).click()
    expect(a.app.locator("#edit-why")).to_be_visible()
    for tool in ("#rotate-left", "#rotate-right", "#crop-toggle", "#edit-reset"):
        expect(a.app.locator(tool)).to_be_disabled()
    p = ready(a)
    assert (p["width"], p["height"]) == (3000, 1000) and p["note"].startswith("Original file"), p
    a.app.locator("label").filter(has=a.app.locator("#original")).click()
    expect(a.app.locator("#edit-why")).to_be_hidden()
    expect(a.app.locator("#rotate-right")).to_be_enabled()
    assert "Edited" not in ready(a)["note"], "the edits were dropped"


def test_edits_go_into_the_queue(net):
    a = state["a"]
    pick(a, write_quadrants(net.images, "queued.png", 300, 200))
    a.app.locator("#rotate-left").click()
    assert ready(a)["width"] == 200
    a.choose(write_pngs(net.images, "joins", 2, seed=61))  # two more files: the queue opens, the edited image first
    expect(a.app.locator("#batch")).to_be_visible(timeout=30_000)
    a.wait_status(r"Ready to share", timeout=120)
    sizes = a.frame.evaluate("batch.map((r) => [r.file.name, r.item?.width, r.item?.height, r.item?.note])")
    assert sizes[0][:3] == ["queued.png", 200, 300] and "rotated" in sizes[0][3], sizes
    assert [s[:3] for s in sizes[1:]] == [["joins-1.png", 240, 160], ["joins-2.png", 240, 160]], sizes
    a.clear_batch()
