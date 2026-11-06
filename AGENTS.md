# AGENTS.md: Pixie

An image-sharing app on Freenet: public images (page link, raw image link,
view counter) and encrypted images (one secret link). Built on `freenet-zig`,
expected next to this folder at `../freenet-zig`.

**Read `../freenet-zig/AGENTS.md` first.** Its constraints apply here: Zig
0.17, no Node.js/npm in the project, no external build tools, commutative
merges, byte-exact wire formats.

## Files

```
src/image.zig       pixie_image: public image (one instance per image)
src/sealed.zig      pixie_sealed: encrypted image + the format, Padmé, reference seal/open, test vector
src/views.zig       pixie_views: view counter of a public image (params = the image's id)
src/uploads.zig     uploads delegate: the user's list; answers only Pixie itself (`d.requireApp()`)
src/addressed.zig   content-addressed contract logic (params = BLAKE3(state)) shared by image.zig and sealed.zig
src/archive.zig     tar.xz -> files, strict (only the layout Pixie writes), + the canonical writer for tests
src/common.zig      max_image, max_page, formats, hasMagic (shared; see "Gotchas")
web/index.html      uploader: compression, packing (tar, stored xz, state), encryption, batch queue, list
web/viewer.html     public viewer template: {{file}} {{width}} {{height}} {{size}} {{kind}}, plus
                    {{views_code}} and {{pixie_app}} (filled in at build time). PINNED by pixie_image
web/sealed.html     encrypted viewer (no placeholders: identical for every encrypted image; PINNED)
tools/gen_page.zig  build step: viewers + freenet.js -> JSON block in the uploader page, and the
                    generated modules `sealed_viewer` (`blake3`, `page`) that pixie_sealed imports
                    and `public_viewer` (`template`) that pixie_image imports
tools/release.zig   build step: the built modules against release/hashes.txt, and previous.js for the page
                    (earlier uploads delegates and pixie_image builds)
release/hashes.txt  the code hash of each module as released, and the earlier uploads delegates (newest first)
build.zig           addContract x3, addDelegate, gen step, release step, addWebApp, addTests (+ tool tests)
```

## Commands

```sh
fdev website init pixie   # once per machine: Pixie's signing key (build.zig names it "pixie")
zig build test
zig build                 # a test build
zig build -Drelease       # a release for the real network: fails unless release/hashes.txt matches
```

`build.zig` gives only the key's *name*; freenet-pack finds the file in the freenet
config directory like `fdev` does. Without the key `zig build` fails (`zig build test`
doesn't need it).

Running on a node: see README.md.

## Releases

`release/hashes.txt` records each module's code hash as released on the real
network (`current <module> <hash>`; `site` is freenet-zig's web container).
Only real releases go there, never test builds. Publish to the real network only
from `zig build -Drelease`: it fails when a module no longer matches (or has no
line yet) and says what the change means. A plain `zig build` doesn't check;
when its uploads delegate isn't the released one, the released one comes first
in its previous delegates, so a test build carries lists over the way the next
release will. On a release:

- **uploads:** move the old hash to a `previous uploads <hash> <note>` line
  (newest first, above the older ones) and put the new one in `current uploads`.
  On every visit the page (`carryOver` in web/index.html) asks each previous
  delegate for its `list`, by code hash alone (freenet.js's `client.delegateAt`:
  the node still has the old Wasm), and adds the entries this one is missing,
  secrets included. "Forget" also sends `remove` to the previous delegates
  (`forgetEarlier`), or the next visit would bring the image back. So keep
  reading the `list` reply format of every previous build, and never remove a
  `previous` line for a build users may still have.
- **pixie_image, pixie_sealed:** images shared from then on get new keys; old
  links keep working (each image carries its own code). Update the `current` line.
  For pixie_image, also move the old hash to a `previous pixie_image <hash> <note>`
  line (newest first): "Keep this image" accepts only images whose id it can
  recompute from a known pixie_image code hash, so a missing line means images of
  that release can't be kept. A test build lists the released one first, like
  uploads.
- **pixie_views:** new public images count under the new code; the list then
  shows no count for older ones (their pages still count). Update the line if
  that's acceptable.
- **site:** must not change. It changes Pixie's id: a new URL, a new key for
  every delegate, and the previous delegates refuse the new page (`requireApp`),
  so lists don't carry over. Keep the `pixie` signing key, freenet-zig's web
  container and the Zig version unchanged.

1.1.0 (e8d16b4) was the first release. 1.2.0 changed uploads (secrets kept, one
value per image), pixie_image and pixie_sealed (the pre-release review fixes) and
lists 1.1.0's delegate as previous.

## Formats (the Zig files are the source of truth)

Public image (`src/image.zig`):

```
state    = [u64 BE meta len][meta JSON][u64 BE archive len][archive: tar.xz]
meta     = {"pixie":1,"file":"image.<ext>","mime":"<type>","width":W,"height":H,"size":N}
archive  = exactly index.html (<= 128 KiB) and image.<ext> (N bytes, <= 4 MiB)
index.html must be the public viewer template filled in from meta (`renderViewer`)
params   = BLAKE3(state)
```

Encrypted image (`src/sealed.zig`):

```
state     = [u64 BE 0: no metadata][u64 BE archive len][archive]
archive   = tar in a STORED xz (uncompressed LZMA2 chunks only): index.html + image.sealed
sealed    = "PXSEALv1" | nonce 12 | commit 32 | AES-256-GCM(plaintext) | tag 16   (AAD = first 52 bytes)
plaintext = [u32 BE inner len][{"mime","width","height","size"}][image][zeros], length = Padmé bucket
keys      = HKDF-SHA256(salt "", secret): "pixie-sealed v1 key", "pixie-sealed v1 commit"
index.html must be the pinned viewer: BLAKE3(index.html) == sealed_viewer.blake3
link      = .../v1/contract/web/<key>/#k=<base64url secret, 43 chars>
```

View counter (`src/views.zig`): params = image id (32 bytes); state =
`"PXVIEWS1"` ++ sorted unique u64 BE tokens, capped at 10,000 by keeping the
lowest; delta = tokens. The uploader creates it (state `"PXVIEWS1"`) right
after the image; the public viewer adds one random token per page view.
Counter id = BLAKE3(views code hash || image id); the gen tool puts the code
hash (BLAKE3 of pixie_views.wasm) in place of `{{views_code}}` at build time.

## Decisions and why

- **One contract per image, whose state is a web app**, so the node serves
  viewer and raw file directly. Content-addressed and immutable
  (`src/addressed.zig`: params = BLAKE3(state), only that state is accepted).
  freenet-zig's web container used to do this; it is now a *signed, updatable*
  site contract (used for Pixie's own uploader page, not for images), so Pixie
  carries the content-addressed logic itself.
- **Separate contract for encrypted images.** pixie_image's guarantee ("this is
  a checked image") can't hold for ciphertext, so the two must be
  distinguishable by code hash.
- **Ciphertext in the archive as `image.sealed`**, not in the web app's
  metadata. The first version put it in the metadata, and the node's gateway
  refused to serve the page: it caps metadata at 1 kB (`MAX_METADATA_SIZE` in
  freenet-core's app_packaging.rs; it also caps the packed site at 100 MB). The
  viewer GETs its own state and reads the archive in plain JS. It has no LZMA
  decoder, so the archive must be a stored xz, which `archive.unpack` requires.
- **The archive reader is strict** (`src/archive.zig`): one stored xz block with
  correct CRCs and nothing after it; a tar of plain ustar files (typeflag '0', no
  prefix, link name, pax or GNU headers), canonical checksums, no duplicate
  names, zero padding and a proper end. The contract reads the archive with
  std.tar; the node's gateway unpacks it with Rust's tar crate. Any archive the
  two could read differently (a pax path, a GNU long name, a duplicate) would let
  the contract check one `index.html` while the gateway serves another, so the
  contracts accept only the exact layout the uploader writes. Every tar header must
  be byte for byte the canonical one for its name and size (`canonicalHeader`: mode
  0644, owner 0, mtime 0, no user names); a mode 000 header, for example, would pass
  every other check and unpack on the node to a file it can't serve. The pinned
  viewer's JS reader is strict the same way (it skips the header check: the
  contract already did it).
- **Key commitment** (HKDF "commit" output stored in clear): AES-GCM isn't key-
  committing, so without it one ciphertext could show different images under
  two links.
- **Padmé padding, enforced by the contract** (plaintext length must be a fixed
  point of padme), so a sloppy client can't leak exact sizes.
- **Random secret per upload**, no deduplication: convergent encryption would
  let anyone holding a candidate image confirm it was shared.
- **The encrypted viewer is pinned** (the user chose this): pixie_sealed accepts
  only the page built from web/sealed.html, by BLAKE3 hash. Otherwise any
  uploader could ship their own page inside an "encrypted image" and it would run
  whenever the link is opened: a hidden read receipt (writing to a contract on
  each open), a fake prompt, misleading content. Pinned, every encrypted link runs
  the one audited page, which only GETs its own contract. The hash covers the
  page with freenet.js inlined, so it's generated at build time
  (tools/gen_page.zig → `sealed_viewer` module, added to the contract with
  `root_module.addImport`). The uploader checks its copy against
  `TEMPLATES.sealed_blake3` before encrypting.
- **The public viewer is pinned too.** It used to be any `index.html` within the
  size limit, so a real `pixie_image` link could run any script: pose as Pixie and
  ask for "Export list" (every encrypted key) or "Import list", or report who opened
  it. Now pixie_image rebuilds the page from the metadata (`renderViewer`: the
  `public_viewer` template with file, width, height, size and kind) and accepts only
  that. Every value comes from the metadata; `{{views_code}}` is filled in at build
  time, since pixie_image would otherwise have to trust a value from the state.
  The uploader's `pixieFill` must give the same bytes: `sizeText` reproduces
  `pixieSize` exactly (checked for every size 1 B to 4 MiB).
- **"Share your own images with Pixie" goes to the Pixie that built the
  contract.** The link's target, `{{pixie_app}}`, is Pixie's own id, filled in at
  build time from freenet-zig's `addAppId` (the id depends only on the signing key
  and the web container, not on the page, so it's known before the page is built).
  It used to be the uploader page's own key, written per upload: an uploader with a
  modified page could point it at a lookalike Pixie. Now it's part of the pinned
  page. Tests use a made-up id (`11111111111111111111111111111111`), so
  `zig build test` needs no key.
- **No counter, no requests besides its own GET, on encrypted images** (the
  user's requirement). The public viewer's counter uses anonymous random tokens.
- **The list answers only Pixie itself** (`d.requireApp()`): freenet-pack sets the
  delegate's parameters to Pixie's app id (the contract id of the signed uploader
  site) and the node attests the sender's id, so no other Freenet app can ask for
  the list and get every key. Entries are stored one per image, `up:<key>` → `<secret|-> <info>` (1.1.0 kept the secret in a separate `sk:<key>`; one value is one file on the node, see Gotchas). (It used
  to be one namespace per asking origin, because the old content-addressed
  container gave every Pixie build a new id.) Pixie's id now comes from its signing
  key, so builds signed with the same key share the list. A different key, or an
  older Pixie, has its own: "Export list" / "Import list"
  (`{"pixie_uploads":1,"items":[{key,secret?,info}]}`, validated on import) move it.
  An import skips keys already in the list, and the delegate never drops or replaces
  a stored secret (`add <key> -` keeps it, a different one fails; only `remove`
  deletes it), so a pasted list can't lose an encrypted image.
- **The uploader saves an entry before the PUT**, with `"p":1` (pending), and
  re-saves it without `p` once the node accepts. On a timeout or a dropped
  connection the entry stays (the PUT may still complete); on a definite error it
  is removed. A public image shared before has the same key (same bytes), so an
  existing confirmed entry is never overwritten with a pending one or removed. Entries from the delegate and from imports are validated
  (`cleanInfo`, key and secret regexes) before they reach the DOM.
- **"Keep this image" (PX-01).** The public viewer links to
  `/v1/contract/web/{{pixie_app}}/#keep=<its key>` (built in JS from the "Share
  your own images" link, since the gen tool allows `{{pixie_app}}` once). Pixie
  (`checkKeep`) GETs the key and accepts it only if BLAKE3(code hash || BLAKE3(state))
  equals the key for this build's pixie_image or one in `PIXIE_PREVIOUS_IMAGES`
  (previous.js): anyone can write a `#keep=` link, and this way neither the link
  nor the node can pass off another contract. It shows the image and asks; on yes
  it saves the entry with `"k":1` (kept, someone else's image) and subscribes. Kept
  entries are labelled "Kept" and have their own keep-alive budget
  (`KEEP_ALIVE_KEPT` = 5, after your own `KEEP_ALIVE` = 10). The delegate treats
  info as opaque, so `k` needed no delegate change; older pages drop it in
  `cleanInfo` and show a kept image as an upload. Public images only: an encrypted
  one would need its secret in the link and a change to the pinned encrypted viewer.
- **Viewers are real HTML files, assembled at build time** by
  `tools/gen_page.zig`, because both need freenet.js (WebSocket GET for the
  encrypted one, the counter for the public one). The uploader reads them from a
  JSON `<script>` block and writes them into each image.
- **Plain JS crypto via WebCrypto** (HKDF, AES-GCM); BLAKE3/base58 come from the
  inlined freenet.js. No Wasm in pages.
- The packer exists in Zig (library `webapp.tar`/`xzStore`, tests only) and in
  JS (real uploads). They needn't be byte-identical; both must produce what the
  contracts accept. `pixieSeal` must match `seal` byte for byte (the test vector).

## Gotchas

- **The node's gateway refuses web-app states with metadata over 1 kB or a packed
  archive over 100 MB** ("failed unpacking contract" in the browser). Public
  images keep their metadata JSON small (`max_metadata` = 1024); encrypted images
  have none.

- **Never import one contract file from another.** Its `comptime {
  exportContract }` would run too, giving the Wasm module two sets of exports.
  Shared code goes in `common.zig` / `archive.zig`.
- Inline scripts in `web/*.html` must never contain `</script` or `<!--`. The
  uploader page holds the viewers only as JSON with `<`, `>`, `&` escaped.
- **The version** shown next to the logo is `.version` in build.zig.zon, put in
  place of `<!-- pixie:version -->` by the gen tool, as it is (e.g. "1.1.0").
  Bump it there; it changes only the uploader page, not images.
- `web/index.html` must contain `<!-- pixie:templates -->`, `<!-- pixie:version -->` and the exact tag
  `<script src="freenet.js"></script>` once each; each viewer must contain
  `<script src="pixie:freenet.js"></script>` once. The gen tool checks.
- Viewer templates must not contain `{{` except real placeholders. The gen tool
  needs `{{views_code}}` and `{{pixie_app}}` exactly once each in viewer.html (it
  fills them in), then allows
  only file, width, height, size and kind there and none in sealed.html, checked
  after freenet.js is inlined. It rejects a freenet.js containing `<!--`, and checks
  both viewers against `common.max_page` (importing src/common.zig as `common`).
- `pixieFill`/`pixieSize` in web/index.html and `renderViewer`/`sizeText` in
  src/image.zig must produce identical bytes, or every public upload is refused.
- Page constants that mirror Zig ones: `PIXIE_MAX_IMAGE` = `max_image`,
  `PIXIE_MAX_PAGE` = `max_page`, `MAX_SIDE` = `max_side`, `MAX_INFO` = `max_info`,
  `MAX_VIEWS` = `max_tokens`.
- **Changing a contract file changes every future key of that kind** (also
  library changes it uses and Zig upgrades). Changing `web/viewer.html`, freenet.js
  or src/views.zig changes the pinned public viewer, so pixie_image's code and every
  new public key. So does Pixie's id (another signing key, or another web container
  build): pixie_image built with someone else's key has a different code hash.
  Old links keep working.
- **The node stores each delegate value as its own encrypted file** (at least one
  4 KiB block) and keeps earlier versions of a value it overwrites in `.snapshots/`
  (up to ~62 per value, thinned over 2 years, 3 MiB budget; removing a value removes
  them: freenet-core `secret_snapshots.rs`). So the list is one value per image, and
  Pixie doesn't delete-then-rewrite to save the old version's file: those versions
  are the user's backups (the user's choice). One list value per bucket was
  considered and rejected: rewriting a bucket on every add makes the node keep up to
  ~62 copies of it, about as much disk as one value per image, and a forgotten
  image's secret would stay in those copies.
- **Changing `src/uploads.zig` gives the delegate a new key, with empty storage**
  (the key is its code hash plus Pixie's id). Users' lists come over only through
  a `previous uploads` line in release/hashes.txt (see "Releases"). Changing the
  uploader page does not: Pixie's id is the same for every build signed with the
  same key. Losing the signing key means no more updates to the uploader site;
  keep it backed up.
- **Pixie's id also depends on the compiled web container**, so a different Zig
  version or freenet-zig change to it gives a different id (and an empty list).
  `zig build -Drelease` refuses that (`current site`).
- The encrypted viewer reloads on `hashchange` (a new key in the same tab).
- **Tab icon and title belong to the node's shell page.** The uploader sets them by
  posting `{ __freenet_shell__: true, type: "favicon", href }` (and `type: "title"`)
  to `window.parent`. The shell accepts only `data:`/`https:` icons, and its CSP
  allows only `data:` images, so the icon is an inline SVG data URL (`PIXIE_ICON`).
  The viewers don't set one: that would change new image keys, and for the pinned
  encrypted viewer the contract too.
- **The public viewer doesn't subscribe to the counter** (it reads the count
  once). The node does drop a closed client's subscriptions (the socket close
  triggers its Disconnect cleanup), but the old viewer subscribed and then the next
  page load updated the same contract within milliseconds, racing that cleanup:
  each reload logged one "Failed to send update notification to client (channel
  closed)" ERROR. Harmless, but noisy. Live counts aren't needed anyway. The
  uploader's keep-alive subscriptions are to images, which never change.
- **Editing web/sealed.html, or a freenet.js change in the library, changes the
  pinned hash, so pixie_sealed's code, so every future encrypted key.** Old
  encrypted links keep working under the old contract code.
- The pinned page must stay valid UTF-8 (the gen tool checks): the browser gets
  it from JSON as a string and re-encodes it, and only valid UTF-8 comes back as
  the same bytes.
- src/image.zig and src/sealed.zig can't go in `addTests(.sources)`, since they
  need the generated `public_viewer` / `sealed_viewer` imports; build.zig has its
  own tests for them.
- The shell forwards the top-level fragment to the iframe (shell_bridge.js,
  capped at 8192 chars) and keeps it in the address bar.

## Verification status (keep honest)

- **Compiled and tested (2026-11-06)** with Zig 0.17.0 against the current
  freenet-zig: `zig build test` and `zig build` pass. That includes the security
  fixes from the pre-release review: canonical tar headers, the pinned public
  viewer, strict inner checks in `open` and the encrypted viewer, the delegate
  keeping secrets, import skipping known keys, and GIF metadata stripping.
- **Cross-checked in JavaScriptCore (macOS `jsc`)** against the Zig code:
  `pixieSize` vs `sizeText` for every size from 1 B to 4 MiB; `pixieFill` with the
  real generated template vs `renderViewer` (byte for byte, non-ASCII included);
  states from the page's own `pixiePack` (24 B to 4 MiB) accepted by `image.parse`;
  the encrypted viewer's new checks on good and bad plaintexts; `pixieGifStrip` on a
  hand-built animated GIF with comment/XMP blocks, truncation and trailing junk;
  every inline script of the built pages parses. Not run in a browser.
- **Viewer pinning: checked end to end** (with the gen step emulated). The viewer
  bytes the browser writes into an encrypted image (after the JSON/UTF-8 round
  trip, with non-ASCII characters) are identical to the pinned page and hash to
  the pinned value. The Zig string escaping of the generated module round-trips.
  With a tampered pin, the uploader refuses to upload and sends nothing.
- **Encryption format: cross-checked.** The test vector in `src/sealed.zig` was
  computed with Python `cryptography` (OpenSSL) from the spec. The page's
  `pixieSeal` (browser WebCrypto, run in Node) produces exactly those bytes, and
  an encrypted state uploaded from Chromium decrypts with Python using the key
  from its link (correct Padmé bucket, zero padding, one-file archive). Zig's
  `seal` is asserted against the same vector, once the tests run.
- **JS packer** (tar + stored xz + state): verified with liblzma and Python's
  `tarfile` (sizes 24 B to 4 MiB).
- **Strict archive reader:** ported line by line to Python. It accepts every
  archive the JS packer writes (1 B to 4 MiB, around the 512 B and 64 KiB
  boundaries), with the same files as liblzma + `tarfile`. It rejects pax
  (`x`/`g`), GNU long names, GNU magic, the ustar prefix, links, directories,
  duplicates, paths, base-256 sizes, compressed xz, a bad CRC, stream padding, a
  second stream, truncation, junk after the tar and missing end blocks. The fake
  node in the browser tests checks every upload with that port. The encrypted
  viewer's JS reader rejects the same kinds of archive.
- **Pages: run in headless Chromium against a fake node** (the gen step and
  freenet-pack emulated in Python with the same algorithm). Public upload; public
  viewer counting 1 → 2 views; encrypted upload; encrypted viewer decrypting,
  refusing a missing key and a wrong key, and recovering when the key changes in
  the same tab; zero counter requests from the encrypted viewer; uploads list with
  public and encrypted entries, export and import, the pending/timeout path.
- **Live node (not re-run since the review fixes):** the user opened an encrypted image on a real node. It failed
  because of the gateway's 1 kB metadata cap, which led to the `image.sealed`
  layout (re-verified with the fake node: empty metadata, stored archive, pinned
  viewer intact, decryption in Chromium and Python). Still open: raw links opened directly, `<img>` across
  contracts in the sandbox (the sandbox CSP seen in freenet-core 0.2.44 allows
  the node's origin and `blob:`), `crypto.subtle` in the sandboxed iframe,
  fragment forwarding (the shell source says yes), the viewers' WebSocket
  requests.

- **"Keep this image" (PX-01, 2026-11-06):** not released (pixie_image changes;
  `zig build -Drelease` stops on it until `current pixie_image` is updated). Checked
  in jsc against the real freenet.js and a fake node: asking, saving as kept,
  subscribing, already kept / own image, an image of the 1.1.0 pixie_image, and
  refusals (another contract's state, pixie_sealed, a node answering with another
  image's state, garbage, not found, malformed keys, a stale check). The viewer
  script builds the right link. States packed by the page's `pixiePack` with the new
  template (24 B to 4 MiB) are accepted by `image.parse`, so `pixieFill` and
  `renderViewer` still agree. Not run in a browser or on a node; the shell's
  handling of a link into another web app with a fragment is still unverified.

- **Several images at once (PX-03, 2026-11-06):** the queue in web/index.html was
  run in jsc only (the built page's script with a fake DOM and node; `prepare` and
  `shareImage` stubbed for the queue, the real `shareImage` for one image). Not
  run in a browser yet.

- **Upgrades: carry-over from 1.1.0 (2026-11-06).** `zig build -Drelease`
  passes with release/hashes.txt; the site key is unchanged (`4NMu7…`) and the
  web container is byte-identical to the e8d16b4 build. Rebuilding e8d16b4 gives
  uploads delegate key `3Xt8s35g…` (code hash `ed3a1bcc…`), the one registered on
  the developer's node, and the page's `delegateAt` computes the same key. A
  changed module makes `-Drelease` fail with its explanation. `carryOver` and
  `forgetEarlier`, extracted from the built page, were run in jsc against fake
  delegates speaking the uploads protocol: missing entries copied (secrets
  included, invalid ones not), entries already present left alone, nothing on a
  second visit, a forgotten image not coming back, no error when the old delegate
  isn't on the node. Not yet run against a real node with a 1.1.0 list.

## Not done yet / ideas

- Always-on pinning via a delegate (needs delegate outbound requests in freenet-zig).
- River integration (README "For other apps").
- Upload progress / longer timeouts.

Planned features are tasks in `tasks/` (index: `tasks/ISSUES.md`, one file per
task, from `tasks/TEMPLATE.md`). Keep a task's file and its row in the index in
step when its status changes.
