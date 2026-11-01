# Pixie ✦ image sharing on Freenet

Share an image publicly, or encrypted so only people with the link can see it.

| Kind | Links |
|---|---|
| Public | page `…/v1/contract/web/<key>/` (with a view counter) and raw image `…/v1/contract/web/<key>/image.webp` |
| Encrypted | one secret link `…/v1/contract/web/<key>/#k=<secret>`; no raw link, no counter |

Links start with `http://127.0.0.1:7509`. Recipients open the same path on
their own node; the key (and for encrypted images the `#k=` part) is what matters.

Built with [freenet-zig](../freenet-zig).

## How it works

- **Every image is its own contract**, and its state is a normal Freenet web
  app: a viewer page plus the image (public) or the ciphertext (encrypted).
  That's why the node can serve the links with no extra machinery.
- **Content-addressed:** parameters = BLAKE3(state), so the key commits to the
  exact bytes. Nobody can change or replace an image, including you.
- **Public images** (`pixie_image`, `src/image.zig`): the contract checks the
  state is a real image: metadata, the archive holding exactly the page and the
  image, matching size and magic bytes, at most 4 MiB.
- **Encrypted images** (`pixie_sealed`, `src/sealed.zig`): the browser encrypts
  with a fresh random 32-byte secret (HKDF-SHA256 → AES-256-GCM, with a key
  commitment) and pads to a Padmé size bucket. The secret only travels in the
  link's `#` fragment, which browsers never send to a server; Freenet's app shell
  passes it to the page. The network stores ciphertext only (`image.sealed` in the
  image's archive). The viewer page fetches its own contract over the node's
  WebSocket API, decrypts, and shows the image. It talks to nothing else.
- **The encrypted viewer is pinned:** `pixie_sealed` accepts only one exact
  `index.html`, the page built from `web/sealed.html` (its BLAKE3 hash is compiled
  into the contract). So any link to a `pixie_sealed` image, whoever uploaded it,
  runs that page and nothing else: no hidden read receipts, no fake prompts.
  This protects links whose contract really is `pixie_sealed`. A look-alike link
  to some other contract runs that contract's own page, and the URL alone doesn't
  show the difference. Apps that check the contract's code hash before opening a
  link (see "For other apps") get the full guarantee.
- **View counter** (`pixie_views`, `src/views.zig`), public images only: one
  contract per image. Each page view adds a random 8-byte token, so it records
  that a view happened, not who viewed. Merging is a set union. It counts up to
  10,000 and then shows "10,000+".
- **Compressed in the browser:** WebP (JPEG where the browser can't write
  WebP), longest side up to 2048 px, aiming for about 1 MB, with EXIF (such as GPS)
  stripped. "Keep the original" uploads the file unchanged; GIFs stay as they are.
- **Your uploads:** a delegate (`src/uploads.zig`) keeps the list on your own
  node, including the keys of encrypted images. It answers only Pixie itself:
  the node attests which app is asking, and the delegate was built knowing
  Pixie's id. Other Freenet apps can't read your keys. "Export list" and "Import
  list" move a list to a Pixie signed with another key by copy and paste (the
  exported text contains the keys, so keep it private).
- **Uploads are saved to the list before they are sent,** marked "not
  confirmed" until the node accepts them, so an encrypted image's key isn't lost
  if the upload times out but still goes through.

```
src/image.zig       pixie_image contract (public images)
src/sealed.zig      pixie_sealed contract + the encryption format (reference seal/open in Zig)
src/views.zig       pixie_views contract (view counter)
src/uploads.zig     uploads delegate (your private list)
src/archive.zig     strict tar.xz reader for the contracts' checks (only the exact layout Pixie writes)
src/common.zig      shared limits and image formats
web/index.html      uploader page (packing, compression, encryption)
web/viewer.html     public image page template
web/sealed.html     encrypted image page (the same for every encrypted image, pinned by pixie_sealed)
tools/gen_page.zig  build step: inlines freenet.js into both viewers and the viewers into the uploader,
                    puts the build.zig.zon version next to the logo,
                    and generates `sealed_viewer` (the pinned page and its hash) for pixie_sealed
assets/logo.svg     the logo (a pixie whose body is the ✦ sparkle); assets/icon.svg: square tab icon
build.zig           3 contracts + delegate + gen step + addWebApp + tests
```

## Build and test

Requires Zig 0.17, with `freenet-zig` next to this folder (`build.zig.zon`
points at `../freenet-zig`).

```sh
fdev website init pixie   # once per machine: the key that signs the uploader (keep it private)
zig build test            # contract, delegate and gen-tool tests, Wasm ABI checks
zig build                 # zig-out/site/ (the uploader, publishable) and zig-out/bin/*.wasm
```

The key's name, `pixie`, is in `build.zig`; the key itself lives in your freenet
config directory (see freenet-zig's docs), not in the project.

## Run on a local node

```sh
freenet local    # macOS app users: /Applications/Freenet.app/Contents/MacOS/freenet-bin local --ws-api-port 7510
fdev publish --code zig-out/site/web_container.wasm --parameters zig-out/site/params.bin \
  contract --state zig-out/site/state.bin    # add --port 7510 after `fdev` if you used 7510
cat zig-out/site/site.txt                     # open the local URL it prints
```

You don't publish the image contracts yourself: the uploader carries their code
and creates one instance per image (plus a counter for public ones).

### First things to check on a live node

1. **Public raw link:** open it in the address bar. You should get the bare image.
2. **Thumbnails** under "Your uploads": `<img>` tags pointing at other
   contracts, from inside a sandboxed app. If they load, River can embed images
   the same way.
3. **Encrypted link:** open it. The page should decrypt and show the image. Then
   remove `#k=…` and check you get the "missing its key" message.
4. **Counter:** open a public page twice; it should go from 1 to 2 views.

## Limits

- Images up to 4 MiB (after compression): WebP, PNG, JPEG, GIF or AVIF.
- **Nothing can be deleted.** "Forget" only removes an image from your list.
- **An encrypted link is the key:** anyone who gets it can see the image, and
  it can't be revoked. It also ends up in browser history (the address bar keeps it).
- Encryption hides the content, type, dimensions and exact size. Nodes still
  see a size bucket, that it's an encrypted Pixie image, and network-level
  traffic.
- **View counts can be inflated:** anyone can add tokens. Treat them as approximate.
- Freenet doesn't guarantee storage. Pixie keeps recent uploads subscribed only
  while it's open.
- Rebuilding a contract changes its code, so new uploads get different keys
  (old links keep working). That includes any change to `web/sealed.html` or to
  freenet.js, because the encrypted viewer is pinned inside `pixie_sealed`.
- **Your list belongs to Pixie's signing key.** Builds signed with the same key
  keep the list and the same address; a Pixie signed with another key starts
  empty (use "Export list" and "Import list"). Changing the uploads delegate itself
  orphans every list. Lose the key and you can't update your Pixie.
- Building with another Zig version changes the uploader's address (the web
  container is compiled by it), which starts an empty list too.
- Each request waits at most 30 s for the node (freenet.js's timeout).

## For other apps (River and friends)

- **Public:** recognize `/v1/contract/web/<key>/image.(webp|png|jpg|gif|avif)` and
  embed it with `<img>`. To be sure it's a Pixie image (and so at most 4 MiB), GET
  the contract with its code and compare the code hash with `pixie_image`'s
  (`zig-out/site/site.txt`, `contract code pixie_image: ...`).
- **Encrypted:** recognize `/v1/contract/web/<key>/#k=<43 chars>`, GET the
  contract, check the code hash is `pixie_sealed`'s, then decrypt as described at
  the top of `src/sealed.zig` (Rust: `hkdf` + `aes-gcm` crates). Check the
  decrypted image's type before showing it. The test vector in `src/sealed.zig`
  lets you check your implementation byte for byte. Only meaningful in private rooms.
