# CLAUDE.md — notes for coding agents

score-prep prepares scanned choir music (PDFs from a document scanner) for distribution. Read
`plan.md` first: it is the living plan. Keep it updated as tasks are completed: tick boxes,
add results, and log decisions in its "Decisions log" table.

## Current state (2026-12-27)

- **M1 (core straightening algorithm) is done** and merged into `main`. Ask the user before
  merging, pushing or opening PRs.
- **M2 (whole-PDF processing) is done** and merged into `main`:
  `score-prep straighten in.pdf -o out.pdf`. Validated end to end on all 733 pages (the "after"
  numbers are measured on the written PDF). See the plan's M2 section.
- **M3 (the app) is done** and merged into `main`. Design and task list: plan.md section 5.
- **M4 (Feature D, full before/after preview) is done** and merged into `main`: side-by-side
  mode, outcome labels on the "after" side, Go to Page / Go to Scan Page. See plan.md Feature D.
  Onion skin and difference modes are ideas only; build them only if Steve asks.
- **Feature B (page numbers) is done** and merged into `main` (after code review): B1 finds the printed numbers, songs and missing numbers (`score-prep page-numbers
  in.pdf`); the app's review screen (Review toolbar button, ⌘R) shows proposals per song, edits and
  approval; B2 draws approved numbers on export (the "after" side marks each change; hold Space to see
  the page as it was). Page numbers never change without Steve's approval. See plan.md.
- **Feature E (copy edges and scanner shadows) is done** and merged into `main` (after code review):
  automatic, with a per-page switch; misses are left to Feature J. See plan.md Feature E.
- **Feature I (placing page numbers by hand) is done** and merged into `main` (after
  code review). See plan.md Feature I.
- **Feature J (erasing by hand) is done** and merged into `main` (after code review): a brush and a
  tool that erases whole marks. See plan.md Feature J.
- **Feature C (printing and tablet versions) is done** and merged into `main` (after code review): one export
  writes both PDFs. See plan.md Feature C.
- Features F, G and K (text tool) are **Preliminary** (M5+). The user will supply requirements, so don't
  build them until they have. Feature H is dropped: Feature J's erase tools cover it.

## Layout

- `Sources/ScorePrepCore` — pure Swift, **no Apple frameworks** (Foundation only), so it builds
  and tests on Linux too. Keep it that way. Pipeline: `Binarizer` → `StaffMetrics` →
  `StaffLineMask` (rough-angle opening plus thickness filter, and `dominantAngle` sweep) →
  `StaffTracer` (strips → tracks → 5-line staves) → `StaffFit` (per-staff parallel quadratic,
  outlier rejection) → `Straightener` (median rotation, then per-staff vertical warp bands in
  the leveled frame, then bilinear remap). `PageAnalyzer` runs the analysis; `SyntheticPage`
  generates distorted test pages; `DebugOverlay` draws the detected lines.
- `Sources/ScorePrepPlatform` — macOS adapters (`ImageFileIO` via ImageIO/CoreGraphics), all
  inside `#if canImport(ImageIO)`. `ScanPDF` reads a page's single image without re-rendering
  (content stream scanned with `CGPDFScanner`; anything else on the page → `unsupported`,
  copied as is). `PageImageCodec` decodes it in its own color space (no conversion) and
  re-encodes it the same way (JPEG/1-bit/lossless). `PDFStraightener` runs pages in a bounded
  task group and writes with a Quartz PDF context. `PDFAnalyzer` measures a PDF's pages.
- Page numbers (Feature B): `MarginMarks` (core) finds small isolated marks above the first staff
  and below the last; `PageNumberReader` (platform) reads them with Vision, each pasted after a
  typeset "Page" (Vision ignores a lone digit), on a dispatch queue (Vision blocking inside a task
  group deadlocked); `PageNumberSequencer` (core) picks one number per page by dynamic programming
  so numbers rise by one per page, then forms songs, title pages, inferred and renumbered pages.
  `PDFPageNumbers` runs it over a PDF. `PageNumberReview` (core) applies Steve's per-page edits
  (`PageNumberEdit`) and works out each page's change (add / replace / move / remove letter); the app's
  `PageNumbersModel` and `PageNumberReviewView` show it, and approval is a snapshot in `project.json`.
  B2: `PageNumberLayout` (core) plans each change (white-outs, place, font) from `PageGeometry`, an
  `InkGrid` and the marks' `MarkStyle`, refusing to draw over ink or near an unread number-sized mark (for an add, that mark is taken as the page's number, printed but not read: `printedUnread`, no change and no warning); so is a crowded mark, `MarginMarks.findCrowded`, that reads as exactly the number); a number cut off at the top edge is redrawn just below the edge, in line with its remains;
  `PageNumberRenderer` (platform) whites out, straightens, then draws; its `corrections(for:options:numbering:)`
  works out the page's move (`inkOffset`) on the page as exported (old number whited out, new one counted as
  ink), and the export and the app's preview both use it. The
  export draws only drawings exactly as approved. In the app, `PageNumberMarks` draws the boxes and
  onion skin on the "after" side; `HoldKeys` shows the page as it was while Space is held, only what is removed while ← is
  held and only what is added while → is held (only on a page with a change; elsewhere the keys work as usual). `SCOREPREP_READER_DEBUG=DIR` saves the images given to Vision.
- Numbers placed by hand (Feature I): for an add, move or replacement that can't be made, `PageNumberLayoutResult.guess` offers a place;
  dragging it saves a `PageNumberPlacement` (original page's pixels) in the page's `PageNumberEdit`, which overrides
  the layout. Such a drawing has `manual` set: no white-outs but the old number of a move or replacement, may lie over ink, and it doesn't count in `inkOffset`,
  so the page stays still under it. A guess is never exported. For a
  `printedUnread` page the place is in `anyway` instead, shown only once Steve clicks Add Number Anyway. A number the
  program adds, moves or replaces by itself can be dragged too (`ManualNumber.State.automatic`); it then has `manual` set but keeps its
  `cutOffArea`, so a cut-off number's remains stay removed, and `automaticPlace`, which counts in
  `inkOffset` in its stead, so the page doesn't shift. In the app `ManualNumberView` shows it in green over
  the preview, not in it (`PreviewModel.Key.needsAfter`).
- Printing version (Feature C): `PrintLayout` (core) adds blank and cover pages between songs by the numbers after
  review; never inside a song. `PDFStraightener.runPacket(…outputs:)` processes each page once and writes all outputs
  (`PacketOutput`); `CoverPage` draws titles. `SongTitleReader` (Vision, on its own dispatch queue) and `SongTitle` suggest
  titles; `SongTitlesModel` holds them in the app, and typed ones are in `PacketPageEntry.songTitle`.
- Edge marks (Feature E): `EdgeArtifacts` (core) finds copy edges (thin lines along an edge, maybe dashed),
  bands (dark streaks near an edge) and shadows touching the edge, only outside the music block and only
  when nothing else is beside them, past their ends or between them and the edge (false positives matter
  most; misses are left to Feature J). Pages without staves are never touched. A new page number may go over
  them only on pages whose switch is on (`PDFPageNumbers.layoutInputs(_:removeEdges:)`). Found on the original with its analysis, whited out before
  straightening (`PageNumberRenderer.corrections/renderStages(…artifacts:)`, `PacketPage.removeEdges`).
  The app's switch is `PacketPageEntry.removeEdges` (on by default); while reviewing page numbers they are
  marked like an old number (`PageNumberMarks(drawing:artifacts:…)`) and the hold keys work on them.
- Erasing by hand (Feature J): `Eraser` (core) fills `EraserStroke`s (original page's pixels, saved in
  `PacketPageEntry.erasures`) with paper before straightening. They have no say in the corrections, so the page never
  moves under the eraser. `MarkPicker` (core) finds the whole mark pressed (connected ink, stopping at the staves);
  `MarkSweep` collects the marks dragged over; they are saved as one stroke with `runs` instead of points. In the app `EraserOverlay` takes the drags and draws strokes the preview lacks;
  `PreviewModel` keeps the old preview up when only the erasures differ (`Key.differsOnlyInErasing`).
  `PacketPageEntry.erasedOn` is the page image's `fingerprint` when it was erased on; if the scan is replaced, the
  erasures are held back in the preview and export, with a banner to apply or discard them. `WindowKey` handles Delete, Esc
  and tool letters (B, M) wherever the focus is; AppKit drops key presses during a drag, so it also polls Esc.
  `PageStepKeys` steps through the pages.
- `Sources/score-prep` — CLI (swift-argument-parser): `straighten in.pdf -o out.pdf [--pages]
  [--rotate-only] [--jpeg-quality] [--debug DIR] [--json] [--jobs] [--edges]` (macOS),
  `edges in.pdf… [--overlays DIR] [--explain]` (what Feature E would remove, and why not),
  `--page-numbers` and `--page-number-review DIR` (B2 testing, automatic plan without review),
  `page-numbers in.pdf [--pages] [--json] [--marks] [--scan-cache FILE] [--print-layout]` (macOS; `--print-layout` lists the pages Feature C adds and the titles read; `--scan-cache` saves the
  slow part so the sequencer can be re-tuned quickly), `straighten-image [--measure] [--json]`, `analyze [--staves] [--pages]` (images or PDFs), `synth`. Negative option values need `=`, e.g. `--rotation=-0.8`.
  PBM/PGM/PPM work everywhere; PNG/JPEG/TIFF on macOS only.
- `App/` — the macOS app (SwiftUI, macOS 27, the new `Document` API). `App/ScorePrep.xcodeproj` is
  hand-written (folder-synced group `App/ScorePrep`, local package reference `..`). Default actor
  isolation is MainActor, so value types used off the main actor are marked `nonisolated`.
  A project (`.scoreprep` package with `project.json`) is a packet of pages from one or more
  scans, referenced by bookmark; analysis results are recomputed, not saved. Every document
  change goes through `ProjectDocument.change(_:undoManager:_:)` (undo is what drives autosave).
  Signing: `App/Signing.xcconfig` (ad hoc by default) includes the gitignored
  `App/Signing.local.xcconfig` with Steve's team, so folder permissions survive rebuilds. Never commit
  the team ID (the repo is public). Mouse wheel zoom and middle-button pan are in `PointerInput`
  (an `NSEvent` monitor); panning moves the `NSScrollView` directly because setting SwiftUI's
  `ScrollPosition` on every drag event lagged and jumped.
  The sidebar is a flat `List` (scan headers are rows) with one `onMove`, and every row is 64 pt;
  sections or shorter rows made reordering redraw wrongly or jump (plan.md, "Lessons: reordering
  the sidebar"). File ▸ Open Recent is `OpenRecentMenu` (AppKit; replaces the system submenu,
  adds a Scans section from `RecentScans`).
- `Scripts/validate_scans.py` — runs `straighten` on every PDF in `TestData/`, measures the output
  PDFs with `analyze`, and writes `Validation/results.csv` and `Validation/summary.md`.
- `Tests/ScorePrepCoreTests` — Swift Testing (`import Testing`), on synthetic pages.
- `Tests/ScorePrepPlatformTests` — macOS only: PDF in/out on a PDF built in the test, plus, when the
  LFS files are present (skipped otherwise), Pavane pp. 1 and 10 and page-number regression tests on
  fa25, fa26-2, sp25-1 and sp25-2.
- `TestData/` — real licensed scans (the choir has licenses to copy them for annotation),
  stored in **Git LFS** (`TestData/**` in `.gitattributes`). Run `git lfs install` once before
  cloning; if the PDFs are ~130-byte text pointers, run `git lfs pull`. CI doesn't fetch them
  (the tests it runs are synthetic), which keeps LFS bandwidth at zero; keep it that way unless tests need
  the scans (GitHub Free includes 10 GiB/month).

## Building and testing

```sh
swift build -c release
swift test            # a few seconds (ScorePrepCore is built with -O even in debug)
# The app:
xcodebuild -project App/ScorePrep.xcodeproj -scheme ScorePrep -derivedDataPath /tmp/scoreprep-dd build
```

CI (`.github/workflows/ci.yml`) runs the core tests on Linux (`swift:6.0`) only. There is no macOS
job (GitHub's macOS runners were often unavailable), so run `swift test` locally on the Mac before
pushing, especially after changing `ScorePrepPlatform`, the CLI, or anything macOS-only.

## Validating on the real scans

### Abbreviations for scan files

During development, we will refer to specific pages in the files in the TestData folder. In order to make it easier
to refer to files, we'll abbreviate their names.

| File Name | Abbreviation |
|---|---|
| SMC Fall 2023 marked music part 1.pdf | fa23-1 |
| SMC Fall 2023 marked music part 2.pdf | fa23-2 |
| SMC Fall 2025 marked music.pdf | fa25 |
| SMC Fall 2026 marked music part 2.pdf | fa26-2 |
| SMC spring 25 part 1 marked.pdf | sp25-1 |
| SMC spring 25 part 2 marked.pdf | sp25-2 |
| SMC Spring 2026 marked music.pdf | sp26 |
| SMC_Fall_2026_marked_music_part_1.pdf | fa26-1 |
| SMC_Spring_2026_Pavane_re-marked.pdf | pavane |

`analyze` reports, per page, the worst staff angle anywhere along a staff and the "excursion"
(peak-to-peak vertical bend of a staff's lines). **Target after straightening: angle < 0.1°
and excursion < 1 px on every music page.** Below that, results are within measurement noise
(fit RMS is 0.3–0.7 px on real scans).

Run the whole set (macOS):

```sh
swift build -c release
Scripts/validate_scans.py                 # all of TestData; ~1.6 min on 8 cores
Scripts/validate_scans.py --overlays /tmp/review   # also save overlays of pages to review
```

Commit the updated `Validation/` files with any algorithm change. Current results (733 pages,
measured on the written PDFs): 725 straightened, median 0.009° / 0.06 px, worst 0.18° / 1.17 px;
7 pages miss the target, all faint engravings at 0.10–0.18°. The 8 unchanged pages are all
text-only, which is correct. Measuring the re-encoded JPEG adds a little noise on faint lines:
at `--jpeg-quality 90`, two of the 7 pass, but the pages look the same at either quality.

To look at one page: `score-prep straighten file.pdf -o /tmp/out.pdf --pages N --debug /tmp/dbg`
(overlay in `/tmp/dbg/page-NNN.jpg`), then `score-prep analyze /tmp/out.pdf --pages N`.

## Lessons from M1 (don't undo these without re-validating)

- Tilt goes in either direction (fa26-1 negative, Pavane positive). Never assume a sign.
- The line-isolation opening must follow the rough page angle; plain horizontal runs fail
  above ~3° of tilt.
- Staves often extend beyond what can be traced. The warp continues along the end tangent
  (`extendedShape`, capped at ±½ staff space) rather than holding constant, which left visible
  bends at line ends (fa26-1 p. 8).
- The warp plausibility limit is 3 staff spaces, measured over traced parts only. fa26-1 p. 16 is
  strongly splayed (2.2° at the top, 0.2° at the bottom) and needs ~1.5 staff spaces. A tighter
  limit silently fell back to rotation only.
- Pages without staves must stay byte-identical (tests check this on synthetic
  blank/text pages).
- Ink threshold: max(Otsu, paper − 55), capped at 215. Faint 1-px staff lines (gray ≈ 190) sit
  just above Otsu's threshold.
- Reject false staves: per-line slopes must agree within 0.25° (hairpins and slurs diverge);
  4-line staves shorter than half the typical staff length are dropped.
- The rotation is about the page center, so it lifts one top corner (≈17 px at 1.2° on a 200 dpi
  letter page) and pushed page numbers near the top edge off the page. `Straightener.inkOffset`
  then moves the result by whole pixels to keep edge ink on the page, ignoring specks, long thin
  lines and slivers near an edge (the paper's edge, which otherwise moved a third of the pages
  by up to 44 px for nothing). About 44 of 733 pages move.
- Line centers are gray-weighted. Mask-pixel centroids snap to whole rows and give ±0.5 px noise.
- Staff lines are snapped to whole output rows (±0.5 px stretch inside a staff). Otherwise faint
  lines that land between two rows fade visibly.
- The refinement pass (re-analyze a gray preview, combine both corrections, resample once) is
  what finds bowed, densely beamed staves the first pass misses. It needs only half as many
  staves as pass 1, because a missed staff keeps its pass-1 correction.

## Lessons from M2

- Quartz's PDF context embeds JPEG data unchanged when drawing a `CGImage` made from JPEG bytes
  (or a page via `drawPDFPage`), and stores identical images once. So untouched pages stay
  byte-identical and straightened pages are JPEG-compressed exactly once, by us.
- ImageIO's JPEG quality scale is not libjpeg's: 0.5 ≈ libjpeg 79, 0.9 ≈ 95. The scanner writes
  ≈ libjpeg 37–55, so 0.9 nearly tripled file sizes. The default is 0.5 (+~40% size, ≈45 dB).
- Decode JPEGs by drawing into a bitmap context in the image's own color space: samples are then
  copied unchanged, and re-encoding with the PDF's color space keeps the colors. Untagged
  DeviceRGB is written by Quartz as ICCBased sRGB, which is how viewers show DeviceRGB anyway.
- Quartz rewrites document info: Creator, Title, Author, Subject and Keywords are copied;
  Producer and the dates become Quartz's. It can't write /Rotate, so rotation is baked in.

## Conventions

- The user (Steve) is in charge of communications for a community choir, works on a Mac with Xcode, and writes the
  requirements. Ask before decisions that are hard to undo.
- Never modify input PDFs. Always write new files.
- Swift 6 language mode with strict concurrency. Use `UncheckedSendable` only for raw buffers
  shared across `DispatchQueue.concurrentPerform` workers that write disjoint rows.
- For code reviews, follow REVIEW.md
