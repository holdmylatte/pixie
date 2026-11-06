# PX-03: Share several images at once

- **Status:** done (2026-11-06; acceptance checked on real nodes: nodetests/test_px03_batch.py)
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

**On real nodes:** nodetests/test_px03_batch.py: 5 files with one not an image, rows, links, list entries, Copy all links, one image as before (all passing, 2026-11-06).

**Done so far (2026-11-06).** In web/index.html: `addFiles` (drop, picker with
`multiple`, paste), the queue (`batch`, `prepareBatch`, `runBatch`, `shareRow`,
`renderRow`, `renderBatch`), and `shareImage`, split out of `share()` and used by
both. Decisions taken:

- One file still goes to the old preview. Two or more open the queue, and an
  image already chosen (not shared yet) joins it. One file dropped onto an open
  queue is added to it.
- "Share all" can be pressed while images are still being prepared: the run
  shares each one as soon as it's ready. Images added during a run make the button
  "Share all (n)", which adds them to the same run.
- Encrypt and Keep original are locked while a run goes (the run keeps the
  Encrypt setting it started with). Changing Keep original prepares every unshared
  row again.
- Up to 50 images in the queue (`MAX_BATCH`); the status line says how many were
  left out. A shared row drops its bytes.
- Rows have a remove button (shared images stay in the list), the queue a
  "Clear". The list is refreshed once per run, not per image, so the view-count
  GETs don't get between the PUTs.

Verified: `zig build test` and `zig build` (gen checks) pass. The built page's
script, run in jsc with a fake DOM and node: the queue (prepared one at a time,
order, failures not stopping the rest, Try again, copy all, add during a run,
remove while waiting, the 50 cap, Keep original, encrypted runs, unconfirmed
uploads), and the single-image path through the real `shareImage` (pending
entry before the PUT, confirmed after, counter, entry removed on refusal).
Acceptance on real nodes: nodetests/test_px03_batch.py (2026-11-06). Not checked: Safari.

Prepare images one at a time, not all at once: decoding several large images in
parallel can use a lot of memory on phones.
