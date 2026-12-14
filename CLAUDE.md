# CLAUDE.md — notes for coding agents

score-prep prepares scanned choir music (PDFs from a document scanner) for distribution. Read
`plan.md` first: it is the living plan. Keep it updated as tasks are completed: tick boxes,
add results, and log decisions in its "Decisions log" table.

## Current state (2026-12-14)

- **M1 (core straightening algorithm) is done** on branch `m1-core-straightening`, which is
  not merged into `main` yet. Ask the user before merging, pushing or opening PRs.
- **Next: M2.** Whole-PDF processing on macOS: extract each page's embedded JPEG, straighten it,
  write a new PDF, and add a `score-prep straighten in.pdf -o out.pdf` subcommand. See the plan's
  Feature A task list for details (keep page size, metadata and ICC profiles; leave pages
  without staves untouched; process pages in parallel).
- Features B–G are **Preliminary**. The user will supply requirements, so don't build them
  until they have.

## Layout

- `Sources/ScorePrepCore` — pure Swift, **no Apple frameworks** (Foundation only), so it builds
  and tests on Linux too. Keep it that way. Pipeline: `Binarizer` → `StaffMetrics` →
  `StaffLineMask` (rough-angle opening plus thickness filter, and `dominantAngle` sweep) →
  `StaffTracer` (strips → tracks → 5-line staves) → `StaffFit` (per-staff parallel quadratic,
  outlier rejection) → `Straightener` (median rotation, then per-staff vertical warp bands in
  the levelled frame, then bilinear remap). `PageAnalyzer` runs the analysis; `SyntheticPage`
  generates distorted test pages; `DebugOverlay` draws the detected lines.
- `Sources/ScorePrepPlatform` — macOS adapters (`ImageFileIO` via ImageIO/CoreGraphics), all
  inside `#if canImport(ImageIO)`. The PDF I/O for M2 goes here.
- `Sources/score-prep` — CLI (swift-argument-parser): `straighten-image`, `analyze [--staves]`,
  `synth`. Negative option values need `=`, e.g. `--rotation=-0.8`.
- `Tests/ScorePrepCoreTests` — Swift Testing (`import Testing`), on synthetic pages.
- `TestData/` — real licensed scans (the choir has licences to copy them for annotation).

## Building and testing

```sh
swift build -c release
swift test            # ~1 min in debug; the synthetic-page tests dominate
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux (`swift:6.0`) and everything on macOS 15.

## Validating on the real scans

`analyze` reports, per page, the worst staff angle anywhere along a staff and the "excursion"
(peak-to-peak vertical bend of a staff's lines). **Target after straightening: angle < 0.1°
and excursion < 1 px on every music page.** Below that, results are within measurement noise
(fit RMS is 0.3–0.7 px on real scans).

M1 results (`.build/release/score-prep` over every page of both PDFs): worst 0.08° / 0.54 px,
median 0.03° / 0.22 px. Fall p.1 (typed program) and Pavane p.10 (handwritten notes) are left
unchanged. Until the PDF reader exists, extract page images with poppler, e.g.
`pdfimages -j file.pdf dir/p` (on macOS: `brew install poppler`), then use the `.jpg` files
directly on macOS.

## Lessons from M1 (don't undo these without re-validating)

- Tilt goes in either direction (Fall file negative, Pavane positive). Never assume a sign.
- The line-isolation opening must follow the rough page angle; plain horizontal runs fail
  above ~3° of tilt.
- Staves often extend beyond what can be traced. The warp continues along the end tangent
  (`extendedShape`, capped at ±½ staff space) rather than holding constant, which left visible
  bends at line ends (Fall p.8).
- The warp plausibility limit is 3 staff spaces, measured over traced parts only. Fall p.16 is
  strongly splayed (2.2° at the top, 0.2° at the bottom) and needs ~1.5 staff spaces. A tighter
  limit silently fell back to rotation only.
- Both pages without staves must stay byte-identical (tests check this on synthetic
  blank/text pages).

## Conventions

- The user (Steve) is in charge of communications for a community choir, works on a Mac with Xcode, and writes the
  requirements. Ask before decisions that are hard to undo.
- Never modify input PDFs. Always write new files.
- Swift 6 language mode with strict concurrency. Use `UncheckedSendable` only for raw buffers
  shared across `DispatchQueue.concurrentPerform` workers that write disjoint rows.
