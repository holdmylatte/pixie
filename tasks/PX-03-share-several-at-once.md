# PX-03: Share several images at once

- **Status:** open
- **Priority:** P1
- **Area:** page
- **Effort:** S to M
- **Depends on:** nothing
- **Changes keys:** no

## Problem

Pixie takes one image at a time: dropping five files shares only the first.
Pasting already works (`document.onpaste`, `web/index.html:964`), but also
only for one.

## Context

- `choose(file)` (`web/index.html:542`) prepares one file into `prepared`;
  `share()` (`:582`) uploads it and calls `showResult`.
- Drop: `choose(e.dataTransfer.files[0])` (`:963`). The file input has no
  `multiple` (`:103`).
- Requests to the node go out one at a time (freenet.js queues them), and a PUT
  of a 4 MiB image can take a while, so a queue must show progress per image.

## What to do

1. Accept several files: `multiple` on the input, all of `dataTransfer.files`
   and `clipboardData.files`.
2. A queue under the drop area: one row per image (thumbnail, size, status:
   preparing, ready, sharing, shared, failed), with the Encrypt and Keep original
   options applying to the whole batch.
3. "Share all" shares them in order. Each finished one shows its links in its
   row (reuse `showResult`'s pieces) and lands in the list as today.
4. A failure doesn't stop the rest. Failed rows get a "Try again".
5. Copy all links at once (one per line), useful for chat.

## Acceptance criteria

- Drop 5 images: all 5 are shared, each gets its own links and list entry.
- One image too large: its row says why; the other 4 still share.
- A single image works exactly as today.

## Notes

Prepare images one at a time, not all at once: decoding several large images in
parallel can use a lot of memory on phones.
