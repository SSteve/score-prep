# CLAUDE.md — notes for coding agents

score-prep prepares scanned choir music (PDFs from a document scanner) for distribution. Read
`plan.md` first: it is the living plan. Keep it updated as tasks are completed: tick boxes,
add results, and log decisions in its "Decisions log" table.

## Current state (2026-12-14)

- **M1 (core straightening algorithm) is done** and merged into `main`. Ask the user before
  merging, pushing or opening PRs.
- **Validated on all 9 sample PDFs (733 pages).** See `Validation/summary.md` and the plan.
- **Next: M2.** Whole-PDF processing on macOS: extract each page's embedded image, straighten it,
  write a new PDF, and add a `score-prep straighten in.pdf -o out.pdf` subcommand. See the plan's
  Feature A task list for details (keep page size, metadata and ICC profiles; leave pages
  without staves untouched; process pages in parallel). Page images are usually colour JPEG
  at 200 or 300 dpi, but `SMC Fall 2025 marked music.pdf` mixes in 81 **1-bit** (Flate) pages.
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
- `Sources/score-prep` — CLI (swift-argument-parser): `straighten-image [--measure] [--json]`,
  `analyze [--staves]`, `synth`. Negative option values need `=`, e.g. `--rotation=-0.8`.
  PBM/PGM/PPM work everywhere; PNG/JPEG/TIFF on macOS only.
- `Scripts/validate_scans.py` — runs straightening over every page of every PDF in `TestData/`
  and writes `Validation/results.csv` and `Validation/summary.md`.
- `Tests/ScorePrepCoreTests` — Swift Testing (`import Testing`), on synthetic pages.
- `TestData/` — real licensed scans (the choir has licences to copy them for annotation),
  stored in **Git LFS** (`TestData/**` in `.gitattributes`). Run `git lfs install` once before
  cloning; if the PDFs are ~130-byte text pointers, run `git lfs pull`. CI doesn't fetch them
  (the tests are synthetic), which keeps LFS bandwidth at zero; keep it that way unless tests need
  the scans (GitHub Free includes 10 GiB/month).

## Building and testing

```sh
swift build -c release
swift test            # ~1 min in debug; the synthetic-page tests dominate
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux (`swift:6.0`) only. There is no macOS
job (GitHub's macOS runners were often unavailable), so run `swift test` locally on the Mac before
pushing, especially after changing `ScorePrepPlatform`, the CLI, or anything macOS-only.

## Validating on the real scans

`analyze` reports, per page, the worst staff angle anywhere along a staff and the "excursion"
(peak-to-peak vertical bend of a staff's lines). **Target after straightening: angle < 0.1°
and excursion < 1 px on every music page.** Below that, results are within measurement noise
(fit RMS is 0.3–0.7 px on real scans).

Run the whole set (needs poppler: `brew install poppler`):

```sh
swift build -c release
Scripts/validate_scans.py                 # all of TestData; ~10 min on 2 cores
Scripts/validate_scans.py --overlays /tmp/review   # also save overlays of pages to review
```

Commit the updated `Validation/` files with any algorithm change. Current results (733 pages):
725 straightened, median 0.007° / 0.05 px, worst 0.19° / 1.28 px; 6 pages miss the target
(faint engravings, one staff each). The 8 unchanged pages are all text-only, which is correct.

To look at a single page: `pdfimages -f N -l N file.pdf /tmp/p` (writes .ppm/.pbm), then
`score-prep straighten-image /tmp/p-000.ppm -o out.ppm --debug-overlay dbg.ppm --measure`
and `score-prep analyze --staves`.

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
- Pages without staves must stay byte-identical (tests check this on synthetic
  blank/text pages).
- Ink threshold: max(Otsu, paper − 55), capped at 215. Faint 1-px staff lines (gray ≈ 190) sit
  just above Otsu's threshold.
- Reject false staves: per-line slopes must agree within 0.25° (hairpins and slurs diverge);
  4-line staves shorter than half the typical staff length are dropped.
- Line centres are gray-weighted. Mask-pixel centroids snap to whole rows and give ±0.5 px noise.
- Staff lines are snapped to whole output rows (±0.5 px stretch inside a staff). Otherwise faint
  lines that land between two rows fade visibly.
- The refinement pass (re-analyse a gray preview, combine both corrections, resample once) is
  what finds bowed, densely beamed staves the first pass misses. It needs only half as many
  staves as pass 1, because a missed staff keeps its pass-1 correction.

## Conventions

- The user (Steve) is in charge of communications for a community choir, works on a Mac with Xcode, and writes the
  requirements. Ask before decisions that are hard to undo.
- Never modify input PDFs. Always write new files.
- Swift 6 language mode with strict concurrency. Use `UncheckedSendable` only for raw buffers
  shared across `DispatchQueue.concurrentPerform` workers that write disjoint rows.
