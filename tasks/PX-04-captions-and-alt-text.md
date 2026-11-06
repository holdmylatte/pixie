# PX-04: Captions and alt text

- **Status:** open
- **Priority:** P2
- **Area:** contracts, viewers, page
- **Effort:** M
- **Depends on:** nothing
- **Changes keys:** new public images (metadata format and pinned viewer)

## Problem

A shared image has no words with it. The viewer's `alt` is always "Image shared
with Pixie" (`web/viewer.html:24`), which tells a screen reader nothing, and
there's no way to say what a picture is.

## Context

- Metadata: `{"pixie":1,"file","mime","width","height","size"}`
  (`src/image.zig:9`, struct at `:57`), capped at 1 KiB (`max_metadata`, `:50`)
  because the node's gateway refuses web-app metadata over 1 kB (AGENTS.md,
  "Gotchas").
- The viewer is rebuilt from metadata by `renderViewer` (`src/image.zig:113`)
  and by the page's `pixieFill`; both must give identical bytes.
- Values are inserted into HTML, so they must be escaped the same way in Zig and
  JS.

## What to do

1. Add an optional `caption` (≤ 280 bytes of UTF-8) to the metadata. Keep
   `"pixie":1` valid without it so old images still parse.
2. Placeholders `{{caption}}` (shown under the image) and `{{alt}}` (the caption,
   or the current default when empty). HTML-escape `& < > "` identically in
   `renderViewer` and `pixieFill`.
3. Page: an optional caption field next to Share.
4. Encrypted images: put the caption in the inner JSON instead
   (`src/sealed.zig`, canonical form) so it stays private. Decide whether to do
   it now or later. Recommend later: it changes the sealed format.

## Acceptance criteria

- A captioned image shows its caption, and `alt` equals it.
- Captions with `<script>`, quotes, emoji and RTL text render as text.
- jsc cross-check: `pixieFill` == `renderViewer` for those captions, byte for byte.
- Metadata stays under 1 KiB at the longest caption.

## Notes

Batch with any other release that changes pixie_image (PX-01), to change the
keys only once.
