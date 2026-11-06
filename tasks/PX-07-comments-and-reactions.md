# PX-07: Comments and reactions

- **Status:** open
- **Priority:** P2
- **Area:** contracts, viewers, page
- **Effort:** L
- **Depends on:** PX-01 or PX-04 (batch the public viewer change)
- **Changes keys:** new public images (pinned viewer), plus a new contract

## Problem

People can view a public image but can't respond to it.

## Context

- The view counter is a per-image contract: params = the image's id, state =
  sorted random tokens, capped, mergeable in any order (`src/views.zig`; id =
  BLAKE3(views code hash ‖ image id), `web/viewer.html:60`). Comments can follow
  the same pattern.
- Anyone can write to such a contract. Counters tolerate that (approximate by
  design); comments can't, without some spam limit.
- Merges must be commutative (`../freenet-zig/AGENTS.md`).

## What to do

1. Start with **reactions** (a fixed set of emoji, counted like views: random
   tokens per emoji). Cheap and spam-tolerant. Ship that first.
2. Comments, later: contract `pixie_comments`, params = image id; state = a set of
   signed comments `{time, text ≤ 500 bytes, pubkey, sig}`, kept newest N (e.g.
   200) so the state stays bounded; merge = union then trim, deterministic.
3. Decide on spam control. Options: proof of work per comment, or only comments
   signed by keys the uploader approves (the uploader's delegate signs an allow
   list). Recommend proof of work first: no accounts.
4. Viewer: reactions bar and a comment list; text inserted with `textContent`
   only.
5. Encrypted images: no comments (no requests besides the image's own GET is a
   requirement; AGENTS.md, "Decisions").

## Acceptance criteria

- Reactions: two nodes react, both see the total after reloading; merging in
  any order gives the same state (contract tests).
- Comments: invalid signature, oversize text and a replayed comment are
  rejected; the state never exceeds its cap.

## Notes

- Comments are public forever on Freenet (no deletion): say so before posting.
- Moderation is the hard part. Without it, a popular image's comments will fill
  with spam within the cap.
