# PX-08: Captions in public albums

- **Status:** blocked (needs the user's decision on whether to do it; don't start before)
- **Priority:** P2
- **Area:** contracts, viewers, page
- **Effort:** M
- **Depends on:** PX-04 (done)
- **Changes keys:** new albums (pixie_album: album.json format and the pinned album page)

## Problem

Since PX-04, an image can have a caption. An encrypted album shows each image's
caption in its lightbox and uses it as alt text. A public album doesn't. There,
a screen reader hears only "Image 3", and the caption is one click away, on the
image's own page ("Open its page").

Use cases: albums that tell a story (a trip, with a line per photo), accessibility
in the grid and the lightbox, and showing captions the same way in both kinds of
album.

## Context

- A public album loads its images as plain `<img>` from their raw links
  (web/album.html, `fill`), which carry no caption. An encrypted album decrypts
  each image's whole state anyway, so it gets the caption for free (`openImage`).
- album.json items are `{key, file, width, height}` (src/album.zig, `albumJson`;
  `max_album_json` sized for 1000 items of at most 104 bytes, `album.zig:83`).
- The uploads list doesn't store captions (`max_info` = 512 bytes in
  src/uploads.zig), so the album editor doesn't know them.

## What to do

Decision first (the user's): do it at all, and when. Recommended (2026-11-06):
skip for the next release (1.2.0), and do it if people ask for captions in public albums.

If yes:

1. Add an optional `caption` to album.json items (last, in JSON.stringify's
   form, never `""`, `common.isPlainText`), and raise `max_album_json`
   (1000 × 280-byte captions, escaped: about 0.6 MB instead of about 100 KB).
2. Editor and "One album": GET each picked public image's state from the node
   (its own uploads are usually cached) and copy the caption from its metadata.
   Decide whether the album owner may edit an album's caption, which would be
   different from the image's own caption. Recommended: no, copy it as it is.
3. web/album.html: show it in the lightbox and use it as alt and in the tile's
   label, as for encrypted items.

Not recommended: having the album page GET an image's state when it opens in the
lightbox. That downloads the whole image a second time to read a short string.

## Acceptance criteria

- A public album of captioned images shows each caption in the lightbox, on
  another node, and uses it as alt.
- `albumJson` matches the page's `pixieAlbumJson` byte for byte, with and
  without captions (jsc + `album.parse`).
- Albums made before still parse and stay editable.

## Notes

Before the next release (1.2.0) this costs no extra key change (pixie_album isn't released yet).
After it, new albums get new ids. Albums of the release stay editable through
`previous pixie_album` (AGENTS.md, "Releases").
