# PX-02: Albums

- **Status:** done (2026-11-06; acceptance checked on two real nodes: nodetests/test_px02_albums.py; ships with the next release, 1.2.0)
- **Priority:** P1
- **Area:** contracts, viewers, uploads delegate, page
- **Effort:** L
- **Depends on:** nothing (PX-03 makes building an album much nicer)
- **Changes keys:** adds a new contract; the uploads delegate changes if it signs albums

## Problem

Every image is its own link. Sharing a trip or a set of screenshots means
sending ten links, and there's no way to add one more later.

## Context

- Images are content-addressed and immutable (`src/addressed.zig`), so an album
  can only *point at* images; it can't contain them.
- An updatable contract needs an owner key: freenet-zig's web container is the
  pattern (signed state, highest version wins, `../freenet-zig/src/webcontainer.zig`).
  Beehive's keeper shows a delegate that holds Ed25519 keys and signs for its own
  app (`../beehive/src/keeper.zig`).
- Encrypted images carry their key in the link fragment (`#k=`, `src/sealed.zig`).

## What to do

1. Decide the album kinds. Recommend both, sharing one format:
   - **Public album:** state = signed `{version, title, items: [image key, …]}`.
   - **Encrypted album:** the same document encrypted with an album secret
     (`#k=` in the album link). Its items carry each image's own secret, so
     one link opens everything.
2. Contract `pixie_album`: params = owner public key (+ a random album id, so one
   owner can have many); valid if signed by the params key; update = higher
   version. Size cap (e.g. 1,000 items).
3. Signing: the uploads delegate (or a new `albums` delegate) keeps one Ed25519
   key per album and signs new versions for Pixie only (`requireApp`). Decide:
   one key per album (unlinkable albums) vs one key per user. Recommend: one per
   album.
4. Album viewer: a new pinned page, like the encrypted viewer (exact bytes,
   checked by the contract), so nobody can ship a lookalike that phishes.
   It fetches each image by key and shows a grid (public: `<img>` of the raw link;
   encrypted: decrypt in the page, as `web/sealed.html` does).
5. Page: "New album", add images from your list, reorder, rename. Albums appear in
   the list as their own entries.

## Acceptance criteria

- Create an album of 3 public images, open it on another node, add a fourth from
  the owner's Pixie: the other node shows 4 after reloading.
- An encrypted album link opens all its images, and the album contract holds no
  readable keys or titles.
- Contract tests: bad signature, lower version, oversize all rejected.

## Design (2026-11-06, for review)

The format is in AGENTS.md ("Formats", Album). Why it looks like that:

- **A web app with a signed state.** The album's state uses the gateway's web-app
  layout, so the node serves the album page at the album's own key, as it does
  for images. It is updatable like freenet-zig's web container (params = public
  key, higher version wins), but with **its own signed message**:
  `"pixie-album v1" | version | BLAKE3(archive)`, not the container's `version |
  archive`. The page then sends the delegate 32 bytes to sign, not a whole
  archive (up to a few hundred KB), and the delegate signs only messages with
  the album prefix, so its keys can't be made to sign anything else. The
  metadata is Pixie's own 76 bytes, not CBOR. This relies on the gateway not
  reading the metadata, the same assumption pixie_image's JSON metadata already
  makes (so verify it on a node first: a public image page served live).
- **One key per album** (the task's recommendation): albums by the same person
  can't be linked by their key. An album id is BLAKE3(album code hash || public key).
- **A new `albums` delegate**, not more of `uploads`. Losing a seed freezes the
  album for good, and every change to a delegate's code gives it new, empty
  storage that only a carry-over can fill (AGENTS.md, "Releases"). So the delegate
  that holds seeds stays small and generic, like beehive's keeper, and changes
  rarely. It gets `previous albums` lines in release/hashes.txt and its own
  carry-over (`export`/`import`). The uploads list keeps the album entries
  (title, album secret) as it keeps images, so `uploads` doesn't change.
- **One pinned viewer for both kinds** (`web/album.html`, no placeholders), checked
  by the contract by BLAKE3 like the encrypted viewer, so nobody can put a
  lookalike page behind an album link. It GETs its own state over the WebSocket,
  reads the stored archive in JS, and then: for album.json, a grid of
  `<img loading=lazy src="/v1/contract/web/<key>/<file>">`; for album.sealed, it
  decrypts with `#k=`, then GETs and decrypts each image (the encrypted viewer's
  code, copied: sharing a file with web/sealed.html would change pixie_sealed's
  pin and every encrypted key). It reads the album once (reload to see changes),
  makes no other requests and has no counter.
- **Links to the images' pages, checked by Pixie** (the user's choice). The
  contract can't check that an item is a Pixie image (it only sees keys), and an
  unchecked link from Pixie's own album page would lend Pixie's look to whatever
  page it opens. So an item links to `/v1/contract/web/{{pixie_app}}/#open=<key>`
  (`&k=<secret>` for encrypted items), and Pixie opens the image's page only if
  the key recomputes from its state and a known pixie_image or pixie_sealed code
  hash (`keptInfo`'s check). Checking in the album page itself would pin those
  hashes into the album contract, so every pixie_image release would change it
  too, and old albums would never learn newer hashes; Pixie's own page is
  updatable under the same id. The album page also has an in-page lightbox and
  "Copy raw link" for public items.
- **Public albums hold public images, encrypted albums encrypted ones.** A public
  album with encrypted items would publish their secrets.
- **Encrypted albums** reuse the encrypted-image construction (key commitment,
  Padmé padding enforced by the contract) under their own magic and HKDF labels.
  The contract sees only the version and a size bucket.
- **Limits:** 1000 items, titles up to 200 bytes. A public album.json of 1000
  items is about 100 KB, an encrypted one about 160 KB before padding.

Plan:

1. **Done (2026-11-06).** AGENTS.md format, then `src/album.zig` with 21 tests:
   signature (other key, replayed version, changed archive, the web container's
   message, bad parameters), metadata, archive layout and the pinned page,
   canonical album.json (order, spaces, escapes, control characters, lone
   surrogates, non-UTF-8, other key spellings, duplicates, limits), album.sealed
   (vector, round trip, wrong secret, tampering, canonical inner form, secrets,
   hidden padding data), the version rule, sync and the size limits. Vectors from
   Python `cryptography` (scratch script; it also reproduces sealed.zig's vector).
   build.zig tests it with a stand-in album page; pixie_album joins the real
   build, release/hashes.txt and the page with step 3.
2. **Done (2026-11-06).** `src/albums.zig`, 6 tests (its signature equals
   album.zig's Python vector; other apps refused; export/import/remove; bad
   requests; non-album secrets skipped). tools/release.zig reads `previous albums`
   (-> `PIXIE_PREVIOUS_ALBUMS` in previous.js) and explains `albums` and
   `pixie_album` changes. Both modules stay out of the real build (and so out of
   release/hashes.txt's `current` lines) until the page uses them (step 4): once
   released, every change to the delegate needs a carry-over.
3. **Done (2026-11-06).** `web/album.html` and the gen step's `album_viewer`
   module (and `album`, `album_blake3` in the uploader's templates JSON). The
   contract's tests now use the real page. Public images load lazily as `<img>`;
   encrypted ones are fetched and decrypted as they scroll into view, one at a
   time. A lightbox with "Open its page" (through Pixie: `#open=<key>`, plus
   `&k=` for encrypted items; Pixie's side is step 4) and "Copy raw link" for
   public items. Checked in jsc (see AGENTS.md, "Verification status"); still
   to check in a browser: WebCrypto decryption, lazy loading, the lightbox.
4. **Done (2026-11-06).** The uploader: "New album" (title, public or
   encrypted, images picked from the list), "Edit" (add, remove, reorder,
   rename; version + 1 signed by the delegate; the album's own page kept), album
   cards in the list (link, Edit, Forget, which drops the key), `#open=` with the
   code-hash check, album keys carried over from earlier albums delegates, and
   pixie_album + albums in the real build. release/hashes.txt and previous.js
   gained `pixie_sealed` and `pixie_album` lists (1.1.0's pixie_sealed added).
   Checked in jsc and against the real contract (AGENTS.md, "Verification status").
5. **Done with step 4.** Export list includes album seeds (the user's choice),
   with a warning that they let anyone change the albums; import takes a seed
   only if it is that album's key.

6. **Done (2026-11-06).** "One album" in the PX-03 queue: the shared images
   become one album after the run, and later runs add to it (`albumFromBatch`,
   through `writeAlbum`, which the editor uses too). 23 checks in jsc.

Checked on real nodes (nodetests/test_px02_albums.py, 2026-11-06): a public album
opened on another node, a fourth image there after reloading, an encrypted album
decrypted there (real WebCrypto in Chromium), "Open its page" through Pixie for
both kinds, "One album" from the queue. The user also made an album and opened
an image from it on their own node (Safari).

Still open:

- At release: `current albums` and `current pixie_album` lines (see ISSUES.md,
  "Next release").
- Not checked: Safari for encrypted albums and editing, carry-over of album keys
  between two real releases (there is no earlier albums delegate yet).

Decided with the user (2026-11-06): a new `albums` delegate, links checked by
Pixie, album seeds in Export list, Pixie's own signed message.

## Notes

**On real nodes:** nodetests/test_px02_albums.py: a public album on another node, a fourth image after reloading, Open its page through Pixie, an encrypted album, One album from the queue (all passing, 2026-11-06).

- Losing the album's signing key (a new delegate without carry-over) freezes the
  album. The carry-over in AGENTS.md, "Releases", must copy album keys too.
- Biggest feature on the list: write the format down in AGENTS.md before coding.
