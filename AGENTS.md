# AGENTS.md: Pixie

An image-sharing app on Freenet: public images (page link, raw image link,
view counter) and encrypted images (one secret link). Built on `freenet-zig`,
a URL dependency in `build.zig.zon` (pinned to a commit) that Zig fetches
itself. To build against a local checkout instead, pass
`--fork=<path to freenet-zig>` to `zig build`. Changing the pinned commit can
change Pixie's id and every module's code hash (see "Releases").

**Read freenet-zig's AGENTS.md first** (in the fetched package, or
<https://github.com/brianvar/freenet-zig>). Its constraints apply here: Zig
0.17, no Node.js/npm in the project, no external build tools, commutative
merges, byte-exact wire formats.

## Files

```
src/image.zig       pixie_image: public image (one instance per image)
src/sealed.zig      pixie_sealed: encrypted image + the format, Padmé, reference seal/open, test vector
src/views.zig       pixie_views: view counter of a public image (params = the image's id)
src/reactions.zig   pixie_reactions: reactions to a public image (PX-07; params = the image's id)
src/memory.zig      pixie_memory delegate: what a node remembers per public image (views counted,
                    reactions given); its Wasm rides inside every public image page
src/album.zig       pixie_album: an album, signed and updatable (PX-02)
src/uploads.zig     uploads delegate: the user's list; answers only Pixie itself (`d.requireApp()`)
src/albums.zig      albums delegate (PX-02): one Ed25519 key per album; signs album versions for Pixie only
src/settings.zig    settings delegate: Pixie's switches (Encrypt, Keep the original, Reactions), for Pixie only
src/addressed.zig   content-addressed contract logic (params = BLAKE3(state)) shared by image.zig and sealed.zig
src/archive.zig     tar.xz -> files, strict (only the layout Pixie writes), + the canonical writer for tests
src/common.zig      max_image, max_page, formats, hasMagic (shared; see "Gotchas")
web/index.html      uploader: editing (rotate, crop, size), compression, packing (tar, stored xz, state), encryption, batch queue, list,
                    albums (editor, signing through the albums delegate, #open=)
web/viewer.html     public viewer template: {{file}} {{width}} {{height}} {{size}} {{kind}} {{caption}} {{alt}},
                    plus {{views_code}}, {{reactions_code}} and {{pixie_app}} (filled in at build time).
                    PINNED by pixie_image
web/sealed.html     encrypted viewer ({{pixie_app}} filled in at build time for its logo link, otherwise
                    identical for every encrypted image; PINNED)
web/album.html      album page (PX-02): public and encrypted albums, items open through Pixie;
                    {{pixie_app}} filled in at build time, otherwise identical for every album. PINNED
tools/gen_page.zig  build step: viewers + freenet.js -> JSON block in the uploader page, and the
                    generated modules `sealed_viewer` (`blake3`, `page`) that pixie_sealed imports,
                    `public_viewer` (`template`) that pixie_image imports and `album_viewer`
                    (`blake3`, `page`) that pixie_album imports
tools/release.zig   build step: the built modules against release/hashes.txt, and previous.js for the page
                    (earlier uploads delegates and pixie_image builds)
release/hashes.txt  the code hash of each module as released, and the earlier uploads delegates (newest first)
build.zig           addContract x5, addDelegate x2, gen step, release step, addWebApp, publish step, addTests (+ tool tests);
                    -Dsigning-key (test only) signs with another key
nodetests/          end-to-end checks on real Freenet nodes (Python + Playwright, test tooling only:
                    nothing there takes part in `zig build`); see nodetests/README.md
```

## Commands

```sh
fdev website init pixie   # once per machine: Pixie's signing key (build.zig names it "pixie")
zig build test
zig build                 # a test build
zig build -Drelease       # a release for the real network: fails unless release/hashes.txt matches
zig build publish         # build, then `fdev publish` the site to your node (-Dnode-port=7509, -Dfdev=<path>);
                          # with -Drelease, only a build that matches release/hashes.txt
nodetests/run.sh          # PX-03, PX-01, PX-02, PX-04, PX-06, PX-07 on real nodes on loopback (about a minute; first run sets up a venv)
```

`build.zig` gives only the key's *name*; freenet-pack finds the file in the freenet
config directory like `fdev` does. Without the key `zig build` fails (`zig build test`
doesn't need it).

Running on a node: see README.md.

## Releases

`release/hashes.txt` records each module's code hash as released on the real
network (`current <module> <hash>`; `site` is freenet-zig's web container).
Only real releases go there, never test builds. Publish to the real network only
from `zig build publish -Drelease` (or `zig build -Drelease`, then `fdev publish`): it fails when a module no longer matches (or has no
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
- **pixie_reactions** (new in 1.2.0, PX-07): like pixie_views. New public images
  take reactions under the new code; older ones keep theirs on their own pages.
- **settings** (new in 1.2.0): a changed delegate starts empty, so the switches go
  back to their defaults once; no `previous` lines needed.
- **pixie_memory** (new in 1.2.0): its Wasm rides inside each public image's page,
  so a change gives new images a new (empty) delegate and old images keep theirs.
  Changing it changes pixie_image's pin too. No `previous` lines needed.
- **albums:** like uploads, but losing the keys freezes the albums. Move the old
  hash to `previous albums <hash> <note>`; the page copies the keys over
  (`carryOverAlbumKeys`: `list`, `export`, `import`). "Forget" on an album also
  drops its key there (`forgetAlbumKey`).
- **pixie_album:** new albums get new ids. Move the old hash to `previous
  pixie_album`: the page finds an album's key by recomputing its id under every
  known pixie_album code (`albumOwnerOf`), so a missing line means albums of that
  release can't be edited. They stay editable because an edit keeps the album's
  own page from its state (the old contract accepts only its own pin).
- **pixie_sealed** also gets `previous pixie_sealed` lines (an album opens its
  encrypted images through Pixie's `#open=`, which checks the code hash).
- **site:** must not change. It changes Pixie's id: a new URL, a new key for
  every delegate, and the previous delegates refuse the new page (`requireApp`),
  so lists don't carry over. Keep the `pixie` signing key, freenet-zig's web
  container and the Zig version unchanged.

Releases so far (release/hashes.txt's `current` lines are the newest one's modules):

- **1.1.0** (e8d16b4): the first.
- **1.2.0** (1cc168a, 2026-11-10): changed uploads (secrets kept, one value per
  image), pixie_image and pixie_sealed (the pre-release review fixes, PX-01, PX-04,
  PX-06, the redesign), and added albums and pixie_album (PX-02), pixie_reactions
  (PX-07), settings and pixie_memory. 1.1.0's uploads, pixie_image and pixie_sealed
  became `previous` lines.
- **1.2.1** (`.version` in build.zig.zon): freenet-zig pinned to 16495c0, whose
  delegates get a new `contract_state` message (the reply to `getContract`); Pixie's
  delegates ignore it, since none asks for a contract. That changed uploads, albums,
  settings, pixie_memory, pixie_image, pixie_sealed and pixie_album; site,
  pixie_views and pixie_reactions are 1.2.0's. 1.2.0's uploads, albums, pixie_image,
  pixie_sealed and pixie_album became `previous` lines.

## Formats (the Zig files are the source of truth)

Public image (`src/image.zig`):

```
state    = [u64 BE meta len][meta JSON][u64 BE archive len][archive: tar.xz]
meta     = {"pixie":1,"file":"image.<ext>","mime":"<type>","width":W,"height":H,"size":N}
           optionally with "caption":C last (PX-04): C at most 280 bytes of UTF-8, no control characters
archive  = exactly index.html (<= 128 KiB) and image.<ext> (N bytes, <= 4 MiB)
index.html must be the public viewer template filled in from meta (`renderViewer`)
params   = BLAKE3(state)
```

Encrypted image (`src/sealed.zig`):

```
state     = [u64 BE 0: no metadata][u64 BE archive len][archive]
archive   = tar in a STORED xz (uncompressed LZMA2 chunks only): index.html + image.sealed
sealed    = "PXSEALv1" | nonce 12 | commit 32 | AES-256-GCM(plaintext) | tag 16   (AAD = first 52 bytes)
plaintext = [u32 BE inner len][{"mime","width","height","size"} or with ,"caption":C last][image][zeros],
            length = Padmé bucket; exactly JSON.stringify's form (`innerJson`); C as for public images, never ""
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

Reactions (`src/reactions.zig`, PX-07): params = image id. A reaction is a random
16-byte secret whose first byte is the reaction (0 to 5: ❤️ 👍 😂 😮 😢 🔥 in the
viewer's `REACTIONS`); the contract stores its token, and publishing the secret
takes the reaction back (only its owner has it):

```
token  = kind | first 7 bytes of BLAKE3(secret)     (u64)
state  = "PXREACT2" | u32 BE n | n tokens (sorted, unique) | undo secrets (16 bytes, sorted, unique)
delta  = u32 BE n | n tokens | undo secrets          (any order)
```

Merge = a pure function of everything seen: a secret brings its token; each
reaction keeps its lowest 1,000 tokens, undone ones included; a secret is kept
only while its token is. So any order gives the same state. A reaction counts
while its token is there and its secret isn't. The uploader creates it
(`"PXREACT2"` + u32 0) next to the counter, unless reactions are off (metadata
`"reactions":false`, rendered into the page as `REACTIONS_ON`). Id =
BLAKE3(reactions code hash || image id), the hash in place of `{{reactions_code}}`.

Memory (`src/memory.zig`, delegate `pixie_memory`, no parameters): the public
viewer carries its Wasm (`{{memory_wasm}}`, base64, and `{{memory_code}}`) and
registers it on whatever node opens the page. Record per asking page, named by
the sender id the node attests: `"img:<id hex>"` -> `"<viewed 0|1>"` then
`" <kind>:<secret hex>"` per reaction. Requests: `get`, `react <kind> <hex>` (->
`ok <hex>` or `had <hex>`: one secret per reaction), `forget <kind>`, `viewed`.

Album (`src/album.zig`, PX-02, released in 1.2.0; the reasons are in
tasks/PX-02-albums.md). Unlike images, an album changes: its owner signs new
versions. One Ed25519 key per album, kept by the `albums` delegate.

```
params     = the album's Ed25519 public key (32 bytes)
state      = [u64 BE meta len][meta][u64 BE archive len][archive]   (a web app: the node serves it)
meta       = "PXALBUM1" | version u32 BE | signature 64             (76 bytes)
signature  = Ed25519 by params over "pixie-album v1" | version u32 BE | BLAKE3(archive)
archive    = tar in a STORED xz, exactly: index.html (the pinned album viewer, built
             from web/album.html with {{pixie_app}} filled in at build time:
             BLAKE3(index.html) == album_viewer.blake3) + album.json OR album.sealed
album.json = {"pixie_album":1,"title":T,"items":[{"key":K,"file":F,"width":W,"height":H},…]}
             exactly this form (key order, no spaces); T at most 200 bytes of UTF-8
             without control characters; 0 to 1000 items; K a base58 contract id
             (32 bytes), unique; F image.<ext> of common.formats; 1 <= W, H <= 16384
album.sealed = "PXALBMv1" | nonce 12 | commit 32 | AES-256-GCM(plaintext) | tag 16  (AAD = first 52 bytes)
plaintext  = [u32 BE inner len][{"title":T,"items":[{"key":K,"secret":S},…]}][zeros],
             length = a Padmé bucket; S = the encrypted image's 43-char secret
keys       = HKDF-SHA256(salt "", album secret): "pixie-album v1 key", "pixie-album v1 commit"
update     = a valid state with a higher version wins (as in freenet-zig's web container);
             summary = version (u32 BE); delta = empty or the whole state
link       = .../v1/contract/web/<album id>/   (encrypted: #k=<album secret, base64url 43>)
```

A public album holds public images only, an encrypted album encrypted images only.
The albums delegate (`src/albums.zig`, Pixie only, `requireApp`) keeps
`album:<public key hex>` -> seed and answers `create` (-> public key),
`sign <public key> <version> <BLAKE3(archive) hex>` (-> signature; it builds the
signed message itself, so it signs nothing but album versions), `list`,
`export <public key>` (-> seed) and `import <seed>`. Albums also get an entry in
the uploads list: `add <album id> <album secret|-> {"t":…,"a":1,"n":"<title>","c":<images>}`
(plus `"e":1` for an encrypted album; the secret is the album's link key).
An album item opens through Pixie: `/v1/contract/web/{{pixie_app}}/#open=<key>`
(`&k=<secret>` for an encrypted item). Pixie checks the key against the known
pixie_image / pixie_sealed code hashes, as for "Keep this image", before it opens
the image's page. "Export list" includes album seeds (marked private).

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
  page. The logo of all three viewer pages (public, encrypted, album) links there
  too. Tests use a made-up id (`11111111111111111111111111111111`), so
  `zig build test` needs no key; the test build's pins of these pages therefore
  differ from the real ones (only the id).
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
- **"Save to your Pixie" (PX-01; called "Keep this image" until 2026-11-06, and
  still `#keep=`, `checkKeep`, `"k":1` in the code).** The public viewer links to
  `/v1/contract/web/{{pixie_app}}/#keep=<its key>` (built in JS from the "Share
  your own images" link, which carries Pixie's id). Pixie
  (`checkKeep`) GETs the key and accepts it only if BLAKE3(code hash || BLAKE3(state))
  equals the key for this build's pixie_image or one in `PIXIE_PREVIOUS_IMAGES`
  (previous.js): anyone can write a `#keep=` link, and this way neither the link
  nor the node can pass off another contract. It shows the image and asks; on yes
  it saves the entry with `"k":1` (kept, someone else's image) and subscribes. Kept
  entries are labelled "Saved" and have their own keep-alive budget
  (`KEEP_ALIVE_KEPT` = 5, after your own `KEEP_ALIVE` = 10). The delegate treats
  info as opaque, so `k` needed no delegate change; older pages drop it in
  `cleanInfo` and show a kept image as an upload. Public images only: an encrypted
  one would need its secret in the link and a change to the pinned encrypted viewer.
  Renamed because "Keep on your node" promised more than it does: opening an image
  already keeps a copy on the node (see Gotchas, "How a node keeps contracts"); what
  saving adds is the list entry and, while Pixie is open, a subscription that puts
  the image last in line for eviction.
- **Albums (PX-02).** "New album" in the list opens an editor: a title, public
  or encrypted (fixed once it holds images; public albums take public images,
  encrypted ones encrypted images), and images picked from the list (cards get a
  "Pick" toggle; others are greyed out). Saving builds album.json or album.sealed,
  packs it with the album page, asks the albums delegate to sign version + 1 over
  BLAKE3(archive), and PUTs (new) or updates (edit). A new album's entry is saved
  first, pending, like an image's; on a definite refusal the entry and the new key
  are removed. "Edit" reads the album back from the network (decrypting an
  encrypted one with the list's secret) and keeps its `index.html`. An album item
  opens through Pixie's `#open=<key>` (`&k=` for encrypted images): Pixie opens
  it if it is in the user's own list (an image they shared or kept, of the right
  kind), or else if its code hash is a known pixie_image / pixie_sealed (`madeBy`,
  as for "Keep this image"); a refusal names the code the node reports. "Export list" includes each album's seed; "Import list" imports it only if
  it really is that album's key (`importAlbumKey`). Both the editor and the queue
  write albums through `writeAlbum`.
- **"One album" in the queue (PX-02).** With the switch on, after each "Share
  all" run (`albumFromBatch`) the queue's shared images that aren't in its album
  yet go in, in queue order: the first time it makes the album (public or
  encrypted, like the images, titled from the field next to the switch), later
  runs ("Try again", images added) sign a new version. Uploads not confirmed are
  left out (they may not exist), a public image shared twice is in it once, and
  images of the other kind are refused with a message. Turning the switch on
  after sharing makes the album from what's already shared. The album's title is
  the one given when it was made; rename it from the list.
- **Captions (PX-04).** Optional, at most 280 bytes of UTF-8 without control
  characters (`common.isPlainText`, `max_caption`). Public images carry it in the
  metadata: pixie_image checks it and renders it into the pinned page twice,
  `{{caption}}` (shown under the image, `dir="auto"`, hidden when empty) and
  `{{alt}}` (the caption, or `common.default_alt`), HTML-escaped (`& < > "`,
  `common.htmlEscape` = the page's `pixieHtml`). Encrypted images carry it in the
  inner JSON, so it stays private; the encrypted viewer and the album page show it
  (lightbox). It went in for 1.2.0 because pixie_image and
  pixie_sealed changed then anyway. The uploader turns line breaks and tabs into spaces and trims
  (`pixieCaption`); the field takes one per image, per row in the queue. Not in the
  uploads list (`max_info` is 512 bytes and changing it changes the delegate) and
  not in public albums (album.json has no field for it; PX-08, waiting for the user's decision).
- **Editing before sharing (PX-06).** Rotate, crop (free or 1:1, 4:3, 3:2, 16:9,
  turned to the image's orientation) and size (2048 px, the default; 1280 px; full
  size up to 4 MB) in the preview, page only, so no key changes. Edits are applied
  while re-encoding: `editedView` gives `compress` a view that draws the turned,
  cropped bitmap at the scale it needs, so there is no full-size copy (a 48 MP
  photo would be 190 MB). Width and height still come from the encoded image. The
  crop box works with a pointer (corners, and edges for a free crop) and the
  keyboard (arrows move, Shift+arrows resize, Enter, Escape). With "Keep the
  original file" on the tools are disabled, and turning it on drops the edits.
  Editing a GIF re-encodes it, so it keeps only its first frame (the note says so).
  One image at a time; an edited image keeps its edits when it joins the queue
  (`row.edits`), but queue rows can't be edited themselves.
- **Reactions (PX-07).** Six fixed reactions in their own contract per image
  (`pixie_reactions`), so pixie_views and every view counter id stay as they were.
  Anonymous: a token says nothing about who reacted. Public images only; the owner
  can turn them off when sharing ("Reactions" switch, `"reactions":false`).
  Comments were left out (the user's call): parked as tasks/PX-09-comments.md.
- **The switches are remembered (settings delegate, 2026-11-06).** Encrypt, "Keep
  the original file" and Reactions stay as the user left them: Pixie's page has no
  storage either (same sandbox), so `loadSettings` reads them from a small
  delegate on connecting (`get`; `set <json>` on every change, `{"e","o","r"}` as
  0/1). A switch changed before they arrive wins. Its own delegate, not a command
  in `uploads`: changing that code would give the list a new key and leave the
  entries behind. Losing the settings costs only switches back at their defaults.
  They can't be known before the first paint (they're on the node, behind the
  WebSocket), so the switches and the drop hint start `.settling`: invisible but
  in place, transitions off; `showSwitches` reveals them once the states are
  applied (about 33 ms after load on a local node), or after 2.5 s without an
  answer. `nodetests/test_settings.py` checks the states at the moment they appear.
- **The node remembers, not the page (pixie_memory, 2026-11-06).** The viewer runs
  in the shell's sandboxed frame without `allow-same-origin` (checked in
  freenet-core's `server/client_api.rs`), so it has no storage: before this, a
  reload allowed another view and the same reaction again, and a reaction couldn't
  be taken back. Now the page registers a delegate it carries (the user chose this
  over "only nodes that ran Pixie": it works for everyone, at about 28 KB more per
  public image) and asks it: a view counts once per node, a reaction is given once
  per node and can be taken back later (the page keeps its secret there). The
  node attests which page asks, so a page sees only its own image's record. The
  page heals on load: a reaction given but never merged is sent again, one taken
  back elsewhere is forgotten. Without the delegate (a node that refuses it) the
  page still works, remembering for the visit only. What it can't stop: someone
  posting tokens straight to the contract, or using another node. With anonymous
  reactions "one per person" can't be enforced, only made inconvenient.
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

- **How a node keeps contracts** (read in freenet-core 0.2.155, commit 39f20c5,
  2026-11-06; paths under `crates/core/src/`). There's no separate cache: a node
  that GETs a contract, and every node relaying the GET or the original PUT,
  *hosts* it (`HostingCause` in `ring/hosting/cache.rs`) until it's evicted. The
  web gateway's GET also subscribes and disconnects at once
  (`server/path_handlers.rs::ensure_contract_cached`). Eviction happens only when
  a node is over its byte budget (default RAM/8, clamped to 128 MiB..1 GiB, plus a
  disk budget), and nothing expires by age. The order (`victim_order`) is: fewest
  local subscriptions, then fewest downstream subscribers, then least recently
  used. A subscription puts a contract last in line but is **not a pin**: it can
  still go as a last resort. When a client disconnects, its subscriptions end and
  the contract gets a fresh recency. An image nobody asks for can vanish from the
  network entirely: "There is no last-resort PUT for a contract lost from near its
  key" (`ring/hosting.rs`). Delegates can subscribe durably (no TTL, kept across
  restarts, 256 per delegate) and can run in the background with a user grant.
  freenet-zig exposes the subscription since 16495c0 (`Delegate.subscribeContract`,
  and `getContract` to read a contract); Pixie doesn't use either yet (PX-10).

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
  `<script src="freenet.js"></script>` once each; each viewer (and web/album.html) must contain
  `<script src="pixie:freenet.js"></script>` once; web/album.html needs `{{pixie_app}}` (at
  least once) and no other placeholder. The gen tool checks.
- **Editing web/album.html (or freenet.js) changes the pinned album page, so
  pixie_album's code, so the id of every new album.** Albums already made keep
  their page and stay editable. The album page has its own copy of the encrypted
  viewer's archive reader and decryption: sharing a file with web/sealed.html
  would change pixie_sealed's pin.
- Viewer templates must not contain `{{` except real placeholders. The gen tool
  needs `{{views_code}}`, `{{reactions_code}}`, `{{memory_wasm}}` and `{{memory_code}}` exactly once and `{{pixie_app}}` at least once in
  viewer.html (it fills them in; `{{pixie_app}}` also wherever it appears in
  sealed.html and album.html), then allows
  only file, width, height, size, kind, caption, alt and reactions there and none in sealed.html, checked
  after freenet.js is inlined. It rejects a freenet.js containing `<!--`, and checks
  both viewers against `common.max_page` (importing src/common.zig as `common`).
- `pixieFill`/`pixieSize` in web/index.html and `renderViewer`/`sizeText` in
  src/image.zig must produce identical bytes, or every public upload is refused.
- Page constants that mirror Zig ones: `PIXIE_MAX_IMAGE` = `max_image`,
  `PIXIE_MAX_PAGE` = `max_page`, `MAX_SIDE` = `max_side`, `MAX_INFO` = `max_info`,
  `MAX_VIEWS` = `max_tokens`, web/viewer.html's `MAX_REACTIONS` / `REACTIONS.length` =
  reactions.zig's `max_per_kind` / `kinds`, `PIXIE_ALBUM_MAX_ITEMS` / `PIXIE_ALBUM_MAX_TITLE` =
  album.zig's `max_items` / `max_title` (and web/album.html's `MAX_ITEMS` / `MAX_TITLE`),
  `PIXIE_MAX_CAPTION` / `PIXIE_DEFAULT_ALT` = common.zig's `max_caption` / `default_alt`
  (and `MAX_CAPTION` in web/sealed.html and web/album.html).
- **Changing a contract file changes every future key of that kind** (also
  library changes it uses and Zig upgrades). Changing `web/viewer.html`, freenet.js,
  src/views.zig, src/reactions.zig or src/memory.zig changes the pinned public viewer, so pixie_image's code and every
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
- **Copying: the old way first** (`legacyCopy` / `pixieCopy` in web/index.html,
  web/viewer.html and web/album.html; `legacyCopy` / `copyLink` in web/sealed.html).
  The shell's iframe has an opaque origin, and Safari and Firefox don't grant it
  `clipboard-write`, so `navigator.clipboard` fails there. The shell's own
  `{ __freenet_shell__: true, type: "clipboard", text }` message doesn't help in
  Safari either: the shell's write runs in a message handler, not in the click, so
  Safari refuses it (an unhandled NotAllowedError logged in the shell, seen on a live
  node). What works in Safari is the old way, inside the click: select the text in
  a hidden textarea and `document.execCommand("copy")` (no length limit). So each
  page tries that first; only if it fails does it try the clipboard API and, inside
  the shell, the shell's message (sent within the click; at most 2048 characters,
  so "Copy all links" then sends whole links and says how many).
- **Test builds and code-hash checks.** "Keep this image" and `#open=` recognise
  images by code hash: this build's and the released ones (release/hashes.txt).
  Every change to the public viewer changes pixie_image's hash, so an image shared
  with an earlier *test* build is unknown to the next one (seen on a live node:
  "This isn't a Pixie image"). Both look in the user's own list first, so their
  own images always open, and "Keep" says "one of your own" instead of refusing;
  someone else's test-build image is refused, by design, and the message names the
  contract code the node reports. To try "Keep" across two nodes before a release,
  run the same build on both.
- **Links between Freenet apps go through the shell** (`pixieGo` and a click
  handler in web/index.html, web/viewer.html and web/album.html). The shell runs
  an app in a sandboxed iframe without top-level navigation, and a shell page
  sends `X-Frame-Options: DENY`, so a plain `<a href="/v1/contract/web/<other>/">`
  loads a blank frame ("Refused to display … in a frame", seen on a live node with
  "Open its page"). Posting `{ __freenet_shell__: true, type: "navigate", href }`
  to the parent makes the shell load another app in the whole tab (a file of the
  same app in the frame). The handler takes plain left clicks on
  `/v1/contract/web/…` links; ctrl/middle clicks and links with a `target` keep
  opening new tabs (`allow-popups-to-escape-sandbox`). Code that navigates (Pixie's
  `#open=`) calls `pixieGo`. web/sealed.html has no links, so it needed no change.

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
- **Live node, albums (2026-11-06):** an album created in the uploader on a node
  shows confirmed in the list (so the node accepted the page's state with the
  delegate's real signature). Found there and fixed: "Open its page" gave a blank
  frame (X-Frame-Options: DENY; links now go through the shell, see Gotchas), and
  images shared with an earlier test build were refused by `#open=` and "Keep"
  (both now check the user's list first). After the fixes the user reported that
  "Open its page" from an album and "Keep this image" on a public image work on the
  node. Not reported on specifically: encrypted albums, editing an album, "One
  album" in the queue, two nodes.
- **Live node (not re-run since the review fixes):** the user opened an encrypted image on a real node. It failed
  because of the gateway's 1 kB metadata cap, which led to the `image.sealed`
  layout (re-verified with the fake node: empty metadata, stored archive, pinned
  viewer intact, decryption in Chromium and Python). Still open: raw links opened directly, `<img>` across
  contracts in the sandbox (the sandbox CSP seen in freenet-core 0.2.44 allows
  the node's origin and `blob:`), `crypto.subtle` in the sandboxed iframe,
  fragment forwarding (the shell source says yes), the viewers' WebSocket
  requests.

- **Captions (PX-04, 2026-11-06):** `zig build test` (image.zig: escaping, the
  longest caption in quotes and in emoji under 1 KiB of metadata, refusals;
  sealed.zig: the inner form with and without a caption, refusals; common.zig). The
  built page's own `pixiePack` (in jsc, with a spec UTF-8 polyfill) made 14 captioned
  states (markup, quotes, emoji, RTL and bidi controls, `{{file}}` and `$&`, 280
  quotes, 70 emoji, tabs and newlines turned into spaces) that the real `image.parse`
  accepts with the release build's pinned template, so `pixieFill` and
  `renderViewer` agree byte for byte; its encrypted inner JSON equals
  `sealed.innerJson` for each, and `open` gives back the caption. The encrypted
  viewer's and the album page's checks, taken from the built pages, agree with
  `open` on 13 good and bad inner forms. On real nodes: `nodetests/test_px04_captions.py`.
  Not in Safari.
- **Editing (PX-06, 2026-11-06):** page only; every Wasm module and pinned page
  byte for byte as before. `nodetests/test_px06_edit.py` (Chromium on a real node)
  with a four-color test image whose pixels are read back from the bytes to be
  shared: rotate right gives the colors in the clockwise places, a keyboard crop
  of the top half gives 200×150 with the right two colors and the shared image's
  page and metadata say 200 × 150; a 1:1 crop dragged with the mouse is square;
  2048 px / 1280 px / full on a 3000×1000 image; Escape keeps the earlier crop;
  Reset; "Keep the original file" disables the tools and drops edits; an edited
  image keeps its edits in the queue. Not in Safari or on a touch screen.
- **Reactions (PX-07, 2026-11-06):** `zig build test` (reactions.zig: canonical
  states, unknown reactions refused, any merge order gives the same state, the
  per-reaction cap keeps the lowest tokens without crowding out other reactions,
  bad deltas, sync); its Wasm passes the ABI check. `nodetests/test_px07_reactions.py`
  on two real nodes: A reacts on its own image (counted once per visit), B sees it
  and reacts, both see ❤️ 2 and 🔥 1 after reloading; no reactions on an encrypted
  image. Found there: the viewer's start-up code reached `let connection` before
  its line ran (a temporal dead zone), and the catch hid it, so neither views nor
  reactions showed; the declarations now come first. The look checked in
  screenshots, light and dark. Not in Safari.
- **Undo, memory, reactions off (2026-11-06):** `zig build test`: reactions.zig v2
  (give and take back, an undo arriving first, every rotation and the reverse of a
  mixed set of updates giving the same state, the cap with undos in any order,
  bad deltas, sync); memory.zig (a view once, one secret per reaction, forget,
  records kept apart per page, bad requests, non-page senders refused); image.zig
  (`"reactions":false` renders `REACTIONS_ON = false`, page and flag must agree).
  `nodetests/test_px07_reactions.py` on two real nodes: a reload counts no second
  view and keeps the reaction as the node's own, counted once; taking it back and
  giving it again; B takes one back; both see the total; "Reactions" off gives no
  bar; none on encrypted images. A filled-in viewer's scripts parse in jsc. Not in
  Safari.
- **Node tests (2026-11-06):** `nodetests/run.sh` runs the acceptance checks of
  PX-03, PX-01 and PX-02 on real Freenet nodes (freenet-bin 0.2.155 from the app)
  on loopback, a gateway with node A and node B, Pixie built with a test key and
  published on both, pages in headless Chromium: 13 checks, all passing, no node
  ERROR lines. With PX-04 (5 more: a captioned public image on the other node,
  markup as text, the default alt, an encrypted caption, queue captions in an
  encrypted album's lightbox, a too-long caption refused) 18, and with PX-06
  (6 more) 24, with PX-07's reactions 28, and with undo, memory and reactions
  off 30, and with the remembered switches (`nodetests/test_settings.py`, checked in
  new tabs so the browser's own form restore can't fake it) 31, all passing. Covered: 5 files at once with one not an image, links and list
  entries, images opening, Copy all links, one image as before; keeping an image
  shared from the other node (through the shell, with the prompt), already kept,
  your own, a non-image key refused; a public album seen on the other node, a
  fourth image after reloading, "Open its page" through Pixie, an encrypted album
  decrypted on the other node and one of its images opened with its key, "One
  album" from the queue. Not covered: Safari, real-network latency, a carry-over
  from 1.1.0 on the real network.

- **Design pass (2026-11-06):** the album editor, the album page and the public
  viewer were restyled (no change to formats or logic). Checked: all page suites
  in jsc; states packed by the page with the new viewer template (24 B to 4 MiB)
  pass `image.parse`, so `pixieFill` and `renderViewer` still agree; the looks
  only in static Quick Look renders (no JavaScript, no hover), not in a browser.
  web/sealed.html was restyled too, with Copy through the shell (the user's
  choice): its reading, decryption and checks are byte for byte the old ones. An
  image encrypted by the page's `pixieSeal` decrypts in the new page in jsc (good,
  missing and wrong key, missing image; one request), and pixie_sealed accepts
  that state with the new pin. Released in 1.2.0 (new encrypted keys; 1.1.0's
  hash is a `previous pixie_sealed` line).

- **Albums, step 1 (PX-02, 2026-11-06):** `src/album.zig` and its 21 tests pass
  (`zig build test`, with a stand-in pinned page); its Wasm passes the ABI check.
  The test vectors (the signed message with Ed25519 seed 7×32, and album.sealed)
  were computed with Python `cryptography` by a script that also reproduces
  sealed.zig's vector byte for byte. Not in the real build yet.
  Step 2: `src/albums.zig` and its 6 tests pass, including signing with the
  vector's seed and getting the vector's signature (the delegate and the contract
  agree on the signed bytes); its Wasm passes the ABI check. tools/release.zig
  reads `previous albums` lines and writes `PIXIE_PREVIOUS_ALBUMS`.
  Step 3: web/album.html, built by the gen tool into `album_viewer` (52 KB with
  freenet.js; the sealed and public pins and every Wasm module stayed byte for
  byte the same). The built page's script ran in jsc against a fake node in 15
  scenarios (36 checks): public album grid, lightbox, links through Pixie, raw
  links, encrypted album and lazily decrypted images (missing, mismatched type),
  socket handling, and refusals of non-canonical encrypted albums. WebCrypto
  isn't in jsc, so the two decryption calls were stubbed (checked for the right
  magic and HKDF label); they're written as in web/sealed.html, checked in
  Chromium before, but not run here. Not run in a browser.
  Step 4 (the uploader): with a pure-JS WebCrypto stand-in for jsc (checked against
  SHA-256, RFC 4231, RFC 5869 and NIST AES-256-GCM vectors, and reproducing
  sealed.zig's vector through the page's own `pixieSeal`), the page's
  `pixieAlbumSeal` gives album.zig's Python vector byte for byte. The built page ran
  in jsc against a fake node and fake delegates (44 checks): public and encrypted
  albums created, picked, edited, renamed, reordered; refusals; PUT refused and
  timed out; `#open=`; export/import with album keys; forget; key carry-over;
  editing an album of an earlier pixie_album build. The four album states it made
  (re-signed, since the fake delegate can't sign) pass the real `album.parse` with
  the real pinned page, and the encrypted ones the reference `open`. Not run in a
  browser or on a node; nothing about albums has run against real Ed25519 signing
  from the page (the delegate's own tests cover signing).
  "One album" in the queue: 23 checks in jsc (album made after a run, failed and
  unconfirmed uploads left out, a duplicate image once, Try again and later runs
  add versions, the other kind refused, turned on after sharing, an encrypted
  album that opens with the list's secret, a refused album write tried again).

- **"Keep this image" (PX-01, 2026-11-06):** released in 1.2.0. Checked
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
  passed with release/hashes.txt as it was then; the site key is unchanged (`4NMu7…`) and the
  web container is byte-identical to the e8d16b4 build. Rebuilding e8d16b4 gives
  uploads delegate key `3Xt8s35g…` (code hash `ed3a1bcc…`), the one registered on
  the developer's node, and the page's `delegateAt` computes the same key. A
  changed module makes `-Drelease` fail with its explanation. `carryOver` and
  `forgetEarlier`, extracted from the built page, were run in jsc against fake
  delegates speaking the uploads protocol: missing entries copied (secrets
  included, invalid ones not), entries already present left alone, nothing on a
  second visit, a forgotten image not coming back, no error when the old delegate
  isn't on the node. Not yet run against a real node with a 1.1.0 list.

- **1.2.1: the freenet-zig update (2026-11-28):** `zig build test`, `zig build`
  and `zig build -Drelease` pass with freenet-zig 16495c0; `nodetests/run.sh`: all
  31 checks pass. The built previous.js lists every 1.2.0 hash from
  release/hashes.txt. Not yet run against a real node with a 1.2.0 list.

## Not done yet / ideas

- Hosting that lasts while Pixie is closed: freenet-core lets a delegate subscribe
  (durable, no TTL), and freenet-zig now exposes it (`subscribeContract`, since
  16495c0). tasks/PX-10-hosting-without-pixie-open.md.
- River integration (README "For other apps").
- Upload progress / longer timeouts.

Planned features are tasks in `tasks/` (index: `tasks/ISSUES.md`, one file per
task, from `tasks/TEMPLATE.md`). Keep a task's file and its row in the index in
step when its status changes.
