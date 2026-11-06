# PX-02: Albums

- **Status:** open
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

## Notes

- Losing the album's signing key (a new delegate without carry-over) freezes the
  album. The carry-over in AGENTS.md, "Releases", must copy album keys too.
- Biggest feature on the list: write the format down in AGENTS.md before coding.
