# PX-04: Captions and alt text

- **Status:** done (2026-11-06; acceptance checked on two real nodes: nodetests/test_px04_captions.py; ships with the next release, 1.2.0)
- **Priority:** P2
- **Area:** contracts, viewers, page
- **Effort:** M
- **Depends on:** nothing
- **Changes keys:** new public images (metadata format and pinned viewer), new encrypted images (pinned viewer); both change in the next release (1.2.0) anyway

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

## Done (2026-11-06)

Decided: encrypted captions now, not later. pixie_sealed changes in the next release (1.2.0) anyway
(the restyled viewer), so the caption in the inner JSON costs no extra key change.

- **Format:** optional `"caption"` (≤ 280 bytes of UTF-8, no control characters,
  `common.isPlainText`) last in the public metadata, and last in the encrypted
  inner JSON (in JSON.stringify's form, `sealed.innerJson`; never `""`). Images
  without one parse as before.
- **Public viewer:** `{{caption}}` in `<p class="caption" dir="auto">` (hidden
  when empty) and `{{alt}}` (caption, or "Image shared with Pixie"), escaped by
  `common.htmlEscape` / `pixieHtml`. The gen tool allows both placeholders and
  leaves room for them (`fill_room`).
- **Encrypted viewer and album page:** accept the caption (same checks as
  `open`), show it under the image / in the lightbox, and use it as alt.
- **Uploader:** a caption field under the preview (Enter shares), one per row in
  the queue (shown in italics once shared); the first image's caption moves into
  the queue with it. Line breaks and tabs become spaces; too long is marked on
  the field and refused before anything is sent.

Checked: Zig tests; the page's `pixiePack` vs `image.parse` and `innerJson` for
14 captions in jsc; the viewers' checks vs `open`; 5 node tests (see AGENTS.md,
"Verification status"). Not in Safari.

Left out (follow-ups if wanted): captions in the uploads list (`max_info` is 512
bytes; raising it changes the uploads delegate) and in public albums (album.json
has no field: PX-08, waiting for the user's decision).
