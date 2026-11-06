# Pixie issues

Every task has a file in this folder with the problem, context (file and line
pointers), steps, and acceptance criteria. This list is sorted by importance.

**Priorities**

- **P0:** settle before the next release.
- **P1:** important features and fixes.
- **P2:** later.

**Statuses:** open · in progress · blocked · done

**Keys.** Each task says which keys it changes. A change to a contract, a pinned
viewer (`web/viewer.html`, `web/sealed.html`, freenet.js) or the uploads delegate
changes keys (AGENTS.md, "Releases"). Old links keep working, but batch such
changes into one release where you can: PX-01, PX-04 and PX-07 all change the
public viewer.

## Open

| ID | Task | Priority | Status | Area | Effort | Changes keys |
|---|---|---|---|---|---|---|
| [PX-05](PX-05-password-links.md) | Password-protected encrypted links | P2 | open | contracts, viewers, page | M | new kind of encrypted image |
| [PX-07](PX-07-comments-and-reactions.md) | Comments and reactions | P2 | open | contracts, viewers, page | L | new public images, new contract |
| [PX-08](PX-08-captions-in-public-albums.md) | Captions in public albums | P2 | blocked: needs the user's decision | contracts, viewers, page | M | new albums |

### Next (2026-11-06)

PX-01, PX-02, PX-03, PX-04 and PX-06 are done: their acceptance checks pass on
real nodes (`nodetests/run.sh`, 24 checks). They ship with the next release,
1.2.0 (1.1.0 is the only release so far).

1. The other P2 tasks: PX-05, PX-07. They change formats, so before the release
   is cheaper than after.
2. Release 1.2.0 (below), when the user decides. Try it in Safari first: none of
   PX-04's or PX-06's pages have run there.

### Next release (1.2.0): what it changes since 1.1.0

`zig build -Drelease` stops on these until release/hashes.txt is updated
(AGENTS.md, "Releases"):

| Module | Why it changed | At release |
|---|---|---|
| uploads | secrets kept, one value per image | 1.1.0's to `previous uploads`; `current` to the new hash |
| pixie_image | the pre-release review fixes (pinned viewer, canonical tar headers), PX-01 (Keep link), PX-04 (captions), links through the shell, the new viewer design, copy fix, logo link | 1.1.0's to `previous pixie_image`; `current` to the new hash |
| pixie_sealed | the pre-release review fixes, the new encrypted viewer design, PX-04 (captions), copy fix (Safari), logo link (its pin now has Pixie's id) | 1.1.0's to `previous pixie_sealed`; `current` to the new hash |
| albums | new (PX-02) | first `current albums` line |
| pixie_album | new (PX-02) | first `current pixie_album` line |
| site, pixie_views | unchanged | nothing |

`.version` in build.zig.zon is already 1.2.0. Run `nodetests/run.sh` on the release
build's pages and try it in Safari before publishing.

## Done

| ID | Task | Priority |
|---|---|---|
| [PX-01](PX-01-keep-alive-for-viewers.md) | "Keep this image alive" for people who view it | P1 |
| [PX-02](PX-02-albums.md) | Albums | P1 |
| [PX-03](PX-03-share-several-at-once.md) | Share several images at once | P1 |
| [PX-04](PX-04-captions-and-alt-text.md) | Captions and alt text | P2 |
| [PX-06](PX-06-crop-rotate-resize.md) | Crop, rotate and resize before sharing | P2 |

## Adding a task

Copy [TEMPLATE.md](TEMPLATE.md) to `PX-NN-short-name.md` with the next free
number, fill it in, and add a row above in priority order. When a task's status
changes, update both its file and its row here.
