# Pixie ✦ image sharing on Freenet

Share an image on [Freenet](https://freenet.org), publicly or encrypted so only
people with the link can see it.

- **Public:** you get a page link (with a view counter, and reactions you can
  turn off when sharing) and a raw image link
  you can embed anywhere.
- **Encrypted:** you get one secret link. The image is encrypted in your
  browser, and the key travels only in the link, never over the network.

Every image is stored on Freenet as its own small web app, so any Freenet node
can show it. Nobody can change or replace an image once it's shared, including you.

![Screenshot](assets/screenshot.png)

## Using it

Pixie's permanent link:

<http://127.0.0.1:7509/v1/contract/web/4NMu7hGUwBswEwQQKK4H7PVbucXq6d8ERKzRRWX5RDFD/>

Open it on your Freenet node (7509 is the node's default port), drop in an image and press **Share**. Pixie
compresses it to WebP (about 1 MB) and strips location and camera data, unless
you tick **Keep the original**. Your uploads are listed below, kept privately on
your own node.

**Albums** put several images under one link: **New album** in your list, pick
images, give it a title. Public albums hold public images; encrypted albums hold
encrypted images, and their link opens all of them. You can add, remove and
reorder images later; the link stays the same. When you share several images
at once, turn on **One album** to get them under one link as well. Only your node can change your
albums (it keeps their keys; **Export list** includes them, so keep it private).

## Build

You need [Zig 0.17](https://ziglang.org/download/). Pixie's source lives on
Freenet, in Hive (a code host on Freenet). To clone it you need a running
Freenet node and Hive's git helper, `git-remote-hive` (every repository page in
Hive shows a one-line install):

```sh
git clone hive://7J1fJevnSjgovwroYUD2HVz132QHJ3UfyC7fm2nQRd2v/pixie
cd pixie
zig build test     # runs all tests; needs nothing else
```

If your node isn't on port 7509, tell the helper first:
`git config --global hive.node 127.0.0.1:7510`.

[freenet-zig](https://github.com/brianvar/freenet-zig) is a URL dependency in
`build.zig.zon`, so Zig fetches it on the first build; you don't clone it.

To build the app itself you also need a signing key, made once per machine
with `fdev` (Freenet's developer tool):

```sh
fdev website init pixie   # creates the key; keep it private and backed up
zig build                 # the app goes to zig-out/site/
```

## Run it on a local node

```sh
freenet local
zig build publish           # builds, then publishes the site to your node with fdev
cat zig-out/site/site.txt   # open the local URL it prints
```

`-Dnode-port=7510` publishes to a node on another port; `-Dfdev=<path>` picks the
`fdev` program (by default the Freenet app's, else `fdev` on your PATH).

To publish a release to the real network, use `zig build publish -Drelease`. It
checks that nothing changed by accident and publishes nothing if something did:
see "Releases" in AGENTS.md.

## Contributing

Issues and pull requests are welcome. Planned work is in
[tasks/ISSUES.md](tasks/ISSUES.md), sorted by priority. Before you start:

- Run `zig build test` before sending changes.
- There's no npm or other build tooling: the pages in `web/` are plain HTML
  and JavaScript, and Zig builds everything.
- [AGENTS.md](AGENTS.md) explains how the pieces fit together, the data
  formats, and why things are done the way they are. Read it before changing a
  contract or a viewer page.
- **Contracts are forever.** Changing a contract or a viewer page changes the
  keys of all new images (old links keep working), so those changes need a good
  reason. Changing the uploads delegate needs a line in `release/hashes.txt`, so
  that users' lists come over to the new one.

## Good to know

- **Nothing can be deleted.** "Forget" only removes an image from your list.
- **An encrypted link is the key.** Anyone who has it can see the image, and it
  can't be revoked. It stays in your browser history.
- **Use your own node.** Whoever runs the node you open a link on can see the
  keys of encrypted images you open there.
- **View counts are approximate.** Anyone can inflate them, and an uploader can
  tell when an image they gave only to you was viewed. Encrypted images have no
  counter.
- Images up to 4 MiB: WebP, PNG, JPEG, GIF or AVIF.
- Freenet doesn't guarantee storage. Every node that opens or passes on an image
  keeps a copy until it runs short of space; images nobody asks for are the first
  to go. While Pixie is open, your node subscribes to your recent uploads, which
  puts them last in line. People who like a public image can help: **Save to
  your Pixie** on its page adds it to their own list, and their Pixie then does
  the same for it.

## For other apps

Other Freenet apps (like River) can show Pixie images inline. Embed public
images with `<img>`; to decrypt encrypted ones, follow the format described at
the top of `src/sealed.zig`, which includes a test vector. Check that the
contract's code hash is Pixie's before trusting a link.

## License

[AGPL-3.0](LICENSE)
