# Pixie issues

Every task has a file in this folder with the problem, context (file and line
pointers), steps, and acceptance criteria. This list is sorted by importance.

**Priorities**

- **P0:** settle before the next release.
- **P1:** important features and fixes.
- **P2:** later.
- **P3:** lowest: parked, not planned. Don't start one without asking the user.

**Statuses:** open · in progress · blocked · done

**Keys.** Each task says which keys it changes. A change to a contract, a pinned
viewer (`web/viewer.html`, `web/sealed.html`, freenet.js) or the uploads delegate
changes keys (AGENTS.md, "Releases"). Old links keep working, but batch such
changes into one release where you can: PX-01, PX-04 and PX-07 all change the
public viewer.

## Open

| ID | Task | Priority | Status | Area | Effort | Changes keys |
|---|---|---|---|---|---|---|
| [PX-08](PX-08-captions-in-public-albums.md) | Captions in public albums | P2 | blocked: needs the user's decision | contracts, viewers, page | M | new albums |
| [PX-10](PX-10-hosting-without-pixie-open.md) | Keep hosting images while Pixie is closed | P2 | blocked: needs delegate outbound messages in freenet-zig | uploads delegate, page; freenet-zig | M | the list (changes in 1.2.0 anyway) |
| [PX-05](PX-05-password-links.md) | Password-protected encrypted links | P3 | open (parked) | contracts, viewers, page | M | new kind of encrypted image |
| [PX-09](PX-09-comments.md) | Comments on public images | P3 | open (parked) | contracts, viewers, page | L | new public images, new contract |

### Next (end of 2026-11-06, last commit c543488; working tree clean)

Done and on main: PX-01, PX-02, PX-03, PX-04, PX-06 and PX-07 (reactions, with
undo, a reactions-off switch, and the node's memory of views and reactions), plus
remembered switches (settings delegate), "Save to your Pixie" (renamed from "Keep
on your node") and `zig build publish`. All acceptance checks pass on real nodes
in Chromium (`nodetests/run.sh`, 31 checks). They ship with the next release,
1.2.0 (1.1.0 is the only release so far).

1. **Safari pass on the user's node** (the user tests there): captions, the crop
   and rotate tools (and the crop box on a touch screen), reactions (give, take
   back, after a reload, the off switch), the switches remembered without
   jumping, "Save to your Pixie". None of these has run outside Chromium.
2. **Then the user decides: PX-10 first, or release 1.2.0 first.** PX-10 (hosting
   while Pixie is closed) needs delegate outbound messages in freenet-zig, then a
   change to the uploads delegate; before 1.2.0 that costs no extra list key
   change, after it one more `previous uploads` line.
3. **Release 1.2.0** (below): set the `current` / `previous` lines, run
   `nodetests/run.sh`, then `zig build publish -Drelease`.

Waiting or parked: PX-08 waits for the user's decision; PX-05 (password links)
and PX-09 (comments) are parked (P3, the user's calls, 2026-11-06).

### Next release (1.2.0): what it changes since 1.1.0

`zig build -Drelease` stops on these until release/hashes.txt is updated
(AGENTS.md, "Releases"):

| Module | Why it changed | At release |
|---|---|---|
| uploads | secrets kept, one value per image | 1.1.0's to `previous uploads`; `current` to the new hash |
| pixie_image | the pre-release review fixes (pinned viewer, canonical tar headers), PX-01 (Keep link), PX-04 (captions), PX-07 (reactions in the viewer, its memory delegate, the reactions-off flag), links through the shell, the new viewer design, copy fix, logo link | 1.1.0's to `previous pixie_image`; `current` to the new hash |
| pixie_sealed | the pre-release review fixes, the new encrypted viewer design, PX-04 (captions), copy fix (Safari), logo link (its pin now has Pixie's id) | 1.1.0's to `previous pixie_sealed`; `current` to the new hash |
| albums | new (PX-02) | first `current albums` line |
| pixie_album | new (PX-02) | first `current pixie_album` line |
| pixie_reactions | new (PX-07, reactions) | first `current pixie_reactions` line |
| pixie_memory | new (the node's memory of views and reactions, inside every public image page) | first `current pixie_memory` line |
| settings | new (Pixie's switches remembered on the node) | first `current settings` line |
| site, pixie_views | unchanged | nothing |

`.version` in build.zig.zon is already 1.2.0. Run `nodetests/run.sh` on the release
build's pages and try it in Safari before publishing.

## Done

| ID | Task | Priority |
|---|---|---|
| [PX-01](PX-01-keep-alive-for-viewers.md) | "Save to your Pixie" (was "Keep this image") for people who view it | P1 |
| [PX-02](PX-02-albums.md) | Albums | P1 |
| [PX-03](PX-03-share-several-at-once.md) | Share several images at once | P1 |
| [PX-04](PX-04-captions-and-alt-text.md) | Captions and alt text | P2 |
| [PX-06](PX-06-crop-rotate-resize.md) | Crop, rotate and resize before sharing | P2 |
| [PX-07](PX-07-comments-and-reactions.md) | Reactions (comments moved to PX-09) | P2 |

## Adding a task

Copy [TEMPLATE.md](TEMPLATE.md) to `PX-NN-short-name.md` with the next free
number, fill it in, and add a row above in priority order. When a task's status
changes, update both its file and its row here.
