# PX-01: "Keep this image alive" for people who view it

- **Status:** done (2026-11-06; acceptance checked on two real nodes: nodetests/test_px01_keep.py; ships with the next release, 1.2.0)
- **Priority:** P1
- **Area:** viewers, page
- **Effort:** M
- **Depends on:** nothing
- **Changes keys:** new public images (the pinned public viewer changes)

## Problem

Freenet doesn't guarantee storage. Today only the uploader's own Pixie keeps an
image hosted: it re-subscribes to the 10 most recent uploads while the page is
open (`KEEP_ALIVE`, `web/index.html:443`, used at `:882`). Once the uploader
stops opening Pixie, nothing keeps an image alive, however many people like it.
Viewers have no way to help.

## Context

- The public viewer (`web/viewer.html`) is pinned: pixie_image accepts only the
  page `renderViewer` builds from the metadata (`src/image.zig:113`). It already
  links to Pixie with `{{pixie_app}}` (filled in at build time, `viewer.html:30`).
- The viewer runs under the image's own contract id, not Pixie's, so it can't
  write to the uploads delegate (`requireApp`, `src/uploads.zig`). Pixie itself
  must do the saving.
- The uploads list stores entries as `<secret|-> <info>`; info is JSON, at most
  512 bytes (`max_info`), validated by `cleanInfo` (`web/index.html:783`).

## What to do

1. Viewer: a "Keep this image" link to
   `/v1/contract/web/{{pixie_app}}/#keep=<this image's key>` (the key comes from
   `location.pathname`, as the page link already does). Pixie's shell forwards
   the fragment to the iframe.
2. Pixie page: on load (and on `hashchange`), read `#keep=`, validate the key
   (`PIXIE_KEY`), GET the contract to check it's a Pixie image (its code hash is
   pixie_image's, current or from an earlier release: keep those hashes in
   release/hashes.txt), show it, and ask "Keep this image on your node?". On yes, `add`
   it with info `{"t":…, "f":…, "k":1}` (`k` = kept, not shared by you), and
   subscribe to it.
3. List: show kept images apart from your own ("Kept" label or a filter), and
   keep them in the `KEEP_ALIVE` rotation. Decide whether kept images count
   toward the 10 or have their own budget. Recommend: their own budget, smaller
   (5), so your own uploads come first.
4. Encrypted images: same idea, but the link must carry the key
   (`#keep=<key>&k=<secret>`), and the encrypted viewer is pinned by hash
   (`src/sealed.zig`), so that's a second, separate change. Recommend: public
   only at first.

## Acceptance criteria

- Opening a public image on node B and clicking "Keep" adds it to B's Pixie list
  as kept, and B subscribes to it while Pixie is open.
- A `#keep=` with a non-Pixie contract or a bad key is refused with a message.
- Tests: `renderViewer` and `pixieFill` still produce identical bytes (see
  AGENTS.md, "Gotchas").

## Notes

**On real nodes:** nodetests/test_px01_keep.py: node B keeps an image shared from node A, through the shell and the prompt; already kept; own image; a non-image key refused (all passing, 2026-11-06).

**Done so far (2026-11-06).** Release option 3: built now, released when the
next release changes pixie_image anyway (PX-04/PX-07 also change the viewer).

- Viewer: "Keep this image on your node" next to "Share your own images",
  shown only by JS and only for a well-formed key.
- Pixie: `checkKeep`, `keptInfo`, `keepIt`, the "Keep this image" card. The key
  is accepted only if BLAKE3(code hash || BLAKE3(state)) equals it for this
  build's pixie_image or an earlier one (not the node's word). Kept entries:
  `"k":1`, labelled "Kept", their own keep-alive budget of 5.
- release/hashes.txt: `previous pixie_image <hash> <note>` lines (1.1.0's added);
  tools/release.zig writes them to previous.js (renamed from
  previous-uploads.js) as `PIXIE_PREVIOUS_IMAGES`, the released one first in a
  test build.

Verified in jsc and with `image.parse` (see AGENTS.md, "Verification status").
Acceptance on two real nodes: nodetests/test_px01_keep.py (2026-11-06), and the
user kept an image on their own node (Safari) after the test-build fix. The shell
does open the link to Pixie with its fragment (through its `navigate` message).

At release (1.2.0): set `current pixie_image` to the built hash and move 1.1.0's
to `previous pixie_image <hash> 1.1.0 (e8d16b4)`.

- Changing viewer.html changes pixie_image's code: do it in a release that
  already changes pixie_image, to change the keys only once.
- A subscription only keeps an image alive while Pixie is open. Always-on
  hosting needs delegate-side requests (AGENTS.md, "Not done yet").

## Renamed (2026-11-06)

"Keep on your node" became **Save to your Pixie** (the prompt: "Save this
image", "Save it"; the list label: "Saved"), because the node already keeps a copy
of any image it opens: freenet-core has no separate cache, it hosts what it GETs
until it runs over its space budget (AGENTS.md, Gotchas, "How a node keeps
contracts"). What saving adds is the list entry, and while Pixie is open a
subscription that puts the image last in line for eviction (not a pin). The code
keeps its names (`#keep=`, `checkKeep`, `"k":1`), so saved entries and links
from earlier builds still work. Hosting that lasts while Pixie is closed: PX-10.
