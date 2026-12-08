# Decision: versions, tags and branches

- **Issue:** mynos-lsxc
- **Date:** 2026-12-08
- **Status:** the first section decided by Cesare and Alessandro on
  2026-12-08. The rules in the second are Cesare's proposal (mynos-lsxc), to
  be confirmed.

## Decided

- **1.0.N is the book's MyNOS**: the branch `v1.x` (tags `v1.0-book`,
  `v1.0`, `v1.0.1`), fixes only. The major number 1 is that branch's alone.
- **The latest MyNOS is 2.x.** The first is **2.0.0**, the version with the
  kernel's regions (address-space-regions.md).
- `main` is the latest MyNOS; `next` is the work in progress, merged into
  `main` once the suites of the three architectures pass. Changes go `v1.x`
  → `main` → `next`, never from `main` into `v1.x`.

## Proposed, to be confirmed

1. **`v1.0.N`**: tagged on `v1.x` only.
2. **`v2.MINOR.0`**: for new features, tagged on `main` after `next` is merged
   into it and the suites pass; never on `next`.
3. **Fixes to a released 2.MINOR** once `main` has moved on: a branch
   `v2.MINOR.x` from its tag, with tags `v2.MINOR.N`.
4. **The native generation** (binary-packages.md: `index-X.Y.json`, the text
   in native programs) has the name of the release that introduced it. It
   changes only when a release stops running the native programs built before.
5. **Packages have versions of their own** (the spec's `VERSION`). A package
   that changed gets a new one before it is published: `pkg upgrade` goes by it.
6. **Tags are annotated** ("MyNOS X.Y.Z: ..."). A GitHub release is made from
   the tag, with `tools/release/release-notes.md`.

The version is the tag's alone (`tools/version.sh`): no file says it. The
commit tagged is the one whose suites passed.

## How 2.0.0 came out

- It was tagged `v1.1.0` for a few hours on 2026-12-08, its generation 1.1.
  2.0.0 is the same but for the names and five packages' version numbers.
- dbdc045c, the last commit before the regions, was tagged `v1.0.2` the same
  day. The tag is deleted: it has new features, so it is no 1.0.N. It is the
  last of generation 1.0: native packages for `index-1.0.json` are built from
  it. A real 1.0.2 will come from `v1.x`.
- Against rule 2, it is tagged before `main` has it: `main` was left alone for
  the moment (the owner), and takes the tagged commit later.
