# Node tests

End-to-end checks of Pixie on real Freenet nodes: the real Wasm on the real
runtime, the real pages in a headless Chromium, real PUTs, GETs and updates
going between two nodes. They run the acceptance checks of the tasks that need
a node (PX-03, PX-01, PX-02, PX-04, PX-06, PX-07) in a few minutes. Modelled on freenet-coin's
`nodetests/`, whose node and cluster helpers they reuse.

Python and Playwright are test tooling only: nothing here takes part in
`zig build` or in what is published. Everything they install stays in this
directory (`.venv/`, `.browsers/`, git-ignored), as do the generated test
signing key (`keys/`) and each run's output (`out/`).

## Run

```sh
nodetests/run.sh                       # every task (a few minutes)
nodetests/run.sh test_px02_albums.py   # one task
nodetests/run.sh -k encrypted          # matching tests
HEADED=1 nodetests/run.sh ...          # watch the browser
NODETESTS_ZIG_ARGS="--fork=$HOME/dev/freenet/freenet-zig" nodetests/run.sh   # against a local freenet-zig
```

Needs: Zig (as for the project), Python 3.10 or newer (`PYTHON=…` to pick one),
and Freenet's `freenet-bin` and `fdev` (from `/Applications/Freenet.app/Contents/MacOS`,
or set `FREENET_BIN_DIR`). The first run creates the venv and downloads Chromium
(about 600 MB). To reuse freenet-coin's instead:

```sh
VENV=../freenet-coin/nodetests/.venv PLAYWRIGHT_BROWSERS_PATH=../freenet-coin/nodetests/.browsers nodetests/run.sh
```

The machine mustn't sleep during a run; on macOS `run.sh` holds it awake with
`caffeinate -i`.

## What a run does

1. `zig build -Dsigning-key=keys/pixie-test.key` once, into `out/build`: Pixie
   signed with a key made for the tests, so they never need or touch the real
   `pixie` key. (`-Dsigning-key` is test-only: `-Drelease` refuses it.) Another
   key is another Pixie id; every node gets the same build.
2. Per test module, its own network on loopback (`harness/cluster.py`): a
   gateway with no other peers, node A and node B, each in `out/<module>/nodes`,
   on free ports (never the app's node or port 7509), every socket checked to
   stay on loopback, so nothing a test shares reaches the real Freenet network.
3. Pixie published on A and B with `fdev publish`; a browser context per node,
   as two people.
4. The scenario, through the pages as a person would use them (the file picker,
   buttons, links through the shell); keys and list entries are read from the
   pages' own globals, to look for exactly those on the other node.

## Scenarios

| Module | Checks |
| --- | --- |
| `test_px03_batch.py` | 5 files at once, one not an image: its row says why and offers "Try again", the other 4 are shared, each with Page/Raw/Key and its own list entry, and each opens on the node; "Copy all links"; a single image works as before |
| `test_px01_keep.py` | A shares; B opens the image's page (image over the network, a view counted), "Save to your Pixie" goes through the shell to B's Pixie, which asks; after "Save it" the image is in B's list as saved; the same link says "Already saved"; A's own image is "one of your own"; a key that isn't a Pixie image is refused |
| `test_px02_albums.py` | A makes a public album of 3; B sees 3; A adds a fourth; B shows 4 after reloading; on B "Open its page" goes through Pixie to the image's page; an encrypted album decrypted on B, and one of its images opened through Pixie with its key; "One album" in the queue gives an album B can open |
| `test_px04_captions.py` | A captioned public image on B: the caption under the image and as alt, markup in it shown as text; no caption keeps the default alt; an encrypted image's caption after decrypting on B; captions typed per row in the queue, shown in an encrypted album's lightbox on B; a caption over 280 bytes refused before sending |
| `test_px06_edit.py` | On a four-color test image, read back from the bytes to be shared: rotate right turns the colors clockwise; a keyboard crop of the top half gives the right size and colors, and the shared image's page says the same size; a 1:1 crop dragged with the mouse is square; the three sizes; Escape and Reset; "Keep the original file" disables the tools; an edited image keeps its edits in the queue |
| `test_px07_reactions.py` | A shares; six reactions, none counted, one view; a reload counts no second view; A reacts with ❤️, a reload keeps it as A's, counted once; A takes it back (a reload agrees) and gives it again; B sees it, reacts with ❤️ and 🔥, takes 🔥 back; after reloading both nodes see ❤️ 2 and nothing else; "Reactions" off gives no bar; none on an encrypted image |
| `test_settings.py` | Encrypt and "Keep the original file" on, Reactions off: a new tab shows the same, with the Share button's label and the hidden Reactions switch to match; turned back, a new tab shows the defaults |

## Output

`out/<module>/final/` after each module, and `out/<module>/<test>/` for a failed
test: each page's text, browser console and screenshot, and the nodes' ERROR
lines. The nodes' own logs are in `out/<module>/nodes/*/log`.

## Layout

```
run.sh, requirements.txt, pytest.ini, conftest.py
harness/node.py      a node on loopback (from freenet-coin)
harness/cluster.py   a gateway and peers (from freenet-coin)
harness/x25519.py    the gateway's public key, for the peers (from freenet-coin)
harness/build.py     zig build with the test key; fdev publish
harness/images.py    test PNGs (standard library only)
harness/pixie.py     drivers: Pixie (uploader, list, albums), image and album pages
test_px*.py          the scenarios
```

The drivers follow the pages' element ids and texts: a page change can need a
driver change here.
