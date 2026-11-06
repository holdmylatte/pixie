# PX-06: Crop, rotate and resize before sharing

- **Status:** done (2026-11-06; checked in Chromium on a real node: nodetests/test_px06_edit.py; not yet in Safari)
- **Priority:** P2
- **Area:** page
- **Effort:** M
- **Depends on:** nothing (PX-03 if editing should work per image in a batch)
- **Changes keys:** no

## Problem

A screenshot often needs cropping and a phone photo rotating. Today you have to
do that in another app before sharing.

## Context

- `prepare(file)` (`web/index.html:502`) decodes to an `ImageBitmap`;
  `compress(bitmap)` (`:474`) draws it to a canvas and encodes WebP;
  `drawPreview` (`:534`) shows it.
- "Keep the original file" skips re-encoding. Editing needs re-encoding, so it
  must turn that off (or be disabled while it's on).

## What to do

1. In the preview: rotate left/right, a crop rectangle with handles (free and
   common ratios), and a max-size choice (original, 2048, 1280 px).
2. Apply edits to the bitmap before `compress`; show the new size and estimated
   file size in `preview-info`.
3. Keyboard and touch support for the crop handles.

## Acceptance criteria

- Crop + rotate gives an image whose width and height match the preview and the
  metadata (pixie_image checks them).
- With "Keep the original" on, the edit tools are disabled with a short reason.

## Notes

No libraries: canvas is enough. Keep the code small: the uploader page is
loaded on every visit.

## Done (2026-11-06)

- **Tools** under the preview: rotate left and right, Crop (with the shapes
  Free, 1:1, 4:3, 3:2, 16:9, portrait on portrait images), Size (2048 px, the
  default; 1280 px; Full, the full resolution while it fits in 4 MB) and Reset.
- **Crop box** over the preview: drag it, its corners, or its edges (free shape
  only); arrows move it, Shift+arrows resize it, Enter applies, Escape goes back.
  Handles sit just inside the box, so none is cut off at the image's edge.
- **No full-size copy:** `editedView` draws the turned, cropped bitmap at
  whatever size `compress` asks for. Width and height come from the encoded image.
- **"Keep the original file"** disables the tools with a reason, and turning it
  on drops the edits. Editing a GIF keeps only its first frame (the note says so).
- **Queue:** an edited image keeps its edits when more files join it. Editing
  rows in the queue isn't done (a follow-up if wanted).

Checked: `nodetests/test_px06_edit.py`, 6 tests in Chromium on a real node,
pixels read back from the bytes to be shared (see AGENTS.md, "Verification
status"). No Wasm module or pinned page changed. Not checked: Safari, touch.
