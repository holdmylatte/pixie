# PX-06: Crop, rotate and resize before sharing

- **Status:** open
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
