# PX-07: Reactions (comments moved to PX-09)

- **Status:** done (2026-11-06, reactions; acceptance checked on two real nodes: nodetests/test_px07_reactions.py; ships with the next release, 1.2.0)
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

## Reactions: done (2026-11-06)

- Contract `pixie_reactions` (src/reactions.zig), one per public image, params =
  the image's id: a set of random 8-byte tokens whose top byte is the reaction
  (0 to 5), each reaction capped at its lowest 1,000. Merge = set union; any
  order gives the same state (tested). pixie_views is unchanged, so view counter
  ids stay as they are.
- Viewer: ❤️ 👍 😂 😮 😢 🔥 under the info chips, a count on each, yours
  highlighted; one of each per visit; "1,000+" past the cap. The id comes from
  `{{reactions_code}}`, filled in at build time. The uploader creates the contract
  next to the counter.
- Checked: contract tests, and `nodetests/test_px07_reactions.py` on two real
  nodes (both see the total after reloading).

## Comments: parked as PX-09 (2026-11-06)

The user's decision: stop at reactions. Comments, and the spam-control choice
they need, are in PX-09-comments.md (P3, parked).

## Follow-up (2026-11-06): undo, no repeats, reactions off

The user asked for three things; the viewer's sandbox (no storage) was the root
of two of them.

1. **Take a reaction back:** a reaction is now a secret's token, and publishing
   the secret takes it back (pixie_reactions state `PXREACT2`; any merge order
   gives the same state, tested). Only the one who reacted has the secret.
2. **The owner can turn reactions off:** a "Reactions" switch when sharing a
   public image; `"reactions":false` in the metadata, rendered into the pinned
   page, so reactions stay off even if someone creates the contract anyway.
3. **No reacting again after a reload:** the page carries a small delegate
   (`pixie_memory`, src/memory.zig) and registers it on the node; it keeps each
   reaction's secret per image page. The same delegate makes a view count once
   per node (the user chose both). Limit: someone posting tokens straight to the
   contract, or from another node, can't be stopped; anonymous reactions can only
   make that inconvenient.

Cost: about 28 KB more per public image (the delegate's Wasm in its page).
Checked: Zig tests, and `nodetests/test_px07_reactions.py` on two real nodes.
