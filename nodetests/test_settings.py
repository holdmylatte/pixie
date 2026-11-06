"""Pixie's switches stay as the user left them (the "settings" delegate, src/settings.zig):

- turn Encrypt and "Keep the original file" on and Reactions off, then open Pixie
  in a new tab: the same three, and what follows from them (the Share button's
  label, the Reactions switch hidden while Encrypt is on);
- they're hidden until those states are in, so nothing flips in view: the
  states at the moment they appear are already the saved ones;
- turn them back: a new tab shows the defaults again.
A new tab, not a reload: a reload could be the browser restoring the form.
"""
from playwright.sync_api import expect

from harness.pixie import wait_for


# Records the switches' states when the options stop being hidden (.settling removed).
SHOWN_WITH = """
document.addEventListener("DOMContentLoaded", () => {
  const options = document.querySelector(".options");
  if (!options || !document.getElementById("encrypt")) return; // not Pixie's page
  window.__shownWith = null;
  new MutationObserver(() => {
    if (window.__shownWith === null && !options.classList.contains("settling")) {
      window.__shownWith = ["encrypt", "original", "reactions"].map((id) => document.getElementById(id).checked);
    }
  }).observe(options, { attributes: true, attributeFilter: ["class"] });
});
"""


def switch(p, id):
    return p.app.locator("label").filter(has=p.app.locator(f"#{id}"))


def saved(p):
    return p.frame.evaluate("settings && settings.sendText('get').then((r) => r[0])")


def test_switches_are_remembered(net):
    a = net.pixie("a")
    expect(a.app.locator("#encrypt")).not_to_be_checked()
    expect(a.app.locator("#reactions")).to_be_checked()
    switch(a, "reactions").click()  # off (it hides once Encrypt is on)
    switch(a, "encrypt").click()
    switch(a, "original").click()
    wait_for(lambda: saved(a) == '{"e":1,"o":1,"r":0}', "the settings saved")
    a.page.close()

    # In every page from now on: the switches' states at the moment they first show.
    a.page.context.add_init_script(SHOWN_WITH)
    b = net.pixie("a")  # a new tab on the same node
    # They appear already as saved: nothing flips in view.
    wait_for(lambda: b.frame.evaluate("window.__shownWith") is not None, "the switches shown")
    assert b.frame.evaluate("window.__shownWith") == [True, True, False], b.frame.evaluate("window.__shownWith")
    expect(b.app.locator("#encrypt")).to_be_checked(timeout=30_000)
    expect(b.app.locator("#original")).to_be_checked()
    expect(b.app.locator("#reactions")).not_to_be_checked()
    expect(b.app.locator("#upload")).to_have_text("Encrypt and share")
    expect(b.app.locator("#reactions-opt")).to_be_hidden()

    switch(b, "encrypt").click()
    switch(b, "original").click()
    switch(b, "reactions").click()
    wait_for(lambda: saved(b) == '{"e":0,"o":0,"r":1}', "the defaults saved")
    b.page.close()
    c = net.pixie("a")
    expect(c.app.locator("#encrypt")).not_to_be_checked()
    expect(c.app.locator("#original")).not_to_be_checked()
    expect(c.app.locator("#reactions")).to_be_checked()
    expect(c.app.locator("#reactions-opt")).to_be_visible()
