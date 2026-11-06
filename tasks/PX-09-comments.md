# PX-09: Comments on public images

- **Status:** open (parked)
- **Priority:** P3 (lowest; don't start without asking the user)
- **Area:** contracts, viewers, page
- **Effort:** L
- **Depends on:** PX-07 (reactions, done: the same per-image contract pattern)
- **Changes keys:** new public images (pinned viewer), plus a new contract

## Problem

People can react to a public image (PX-07) but can't write anything about it.

## Why it's parked (2026-11-06)

The user's decision: stop at reactions. Anyone on Freenet could post, comments
can never be deleted, and without moderation a popular image's comments fill
with spam up to the cap: permanent text on someone's image page that its owner
can't remove.

## Context

- Reactions and views are per-image contracts of anonymous random tokens
  (src/reactions.zig, src/views.zig): spam-tolerant because they're only counts.
  Comments are text, so they aren't.
- Merges must be commutative (`../freenet-zig/AGENTS.md`).
- The public viewer is pinned (pixie_image), so a comment list means a new
  pixie_image code and new public keys.

## What to do, if it comes back

1. Contract `pixie_comments`, params = image id; state = a set of comments
   `{time, text ≤ 500 bytes, …}`, kept newest N (e.g. 200) so the state stays
   bounded; merge = union then trim, deterministic.
2. Spam control, the user's call. Options asked on 2026-11-06:
   - proof of work per comment (a few seconds in the browser; anonymous; slows
     spam, doesn't stop it; comments stay forever);
   - only comments the owner approves (the page shows those on a list the
     owner's Pixie signs; no spam shown; the owner moderates; the most work).
3. Viewer: a comment list, text inserted with `textContent` only; say before
   posting that comments are public and permanent.
4. Encrypted images: no comments (their page makes no requests besides its own GET).

## Acceptance criteria

- Invalid or oversize comments and replays are rejected; the state never exceeds
  its cap; merging in any order gives the same state (contract tests).
- Two nodes comment and both see both comments after reloading.
