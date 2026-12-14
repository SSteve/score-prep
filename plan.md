# score-prep — Development Plan

score-prep is a macOS app that gets scanned choir music ready to hand out. It takes the PDFs a document scanner produces and makes every staff line horizontal. Later it will also number pages, lay pages out for folders and tablets, and clean up scanning artifacts.

This file is the project's working plan. Tick a box when its task is done, and add new tasks, decisions and features here as they come up.

**Status key:** `[ ]` not started · `[~]` in progress · `[x]` done
**Feature status:** **Planned** (design agreed) · **Preliminary** (placeholder: details still to come from Steve)

---

## 1. Platform and language

**Target:** macOS only, as a native app with a command-line tool alongside it.

**Decision: Swift.** The first proposal was Rust for a command-line tool. With a Mac-only app and a real UI now in scope, Swift is the better fit:

| Need | Swift on macOS | Rust |
|---|---|---|
| UI (page browser, before/after preview, settings) | SwiftUI and AppKit, native | Needs a Swift/AppKit front end anyway (FFI), or a non-native toolkit (Tauri, egui) |
| Reading and writing PDFs, and inserting pages | PDFKit / Core Graphics, built in | Third-party crates (lopdf) |
| JPEG decoding and encoding, colour management | ImageIO, built in | Third-party crates |
| Fast image maths (warps, morphology, histograms) | Accelerate (vImage, vDSP), Core Image on the GPU | Fast, but by hand or with crates |
| Distribution | One signed `.app` built in Xcode | Two toolchains, an FFI bridge and more complicated signing |

A Rust core with a Swift UI would work, but it adds a build bridge and a second language with little gain, since Apple's frameworks already cover PDFs, images and fast pixel processing.

**Minimum OS:** macOS 14 (Sonoma), for current SwiftUI features. Revisit if Steve's Mac runs something older.

### Keep the core portable

The image-analysis algorithms (staff detection, line fitting, building the warp field) will be written in plain Swift over a simple grayscale pixel-buffer type, with no Apple framework imports. This has two benefits:

- The algorithms can be built and unit-tested on Linux (`swift test`), so development can also happen away from a Mac.
- PDFKit, ImageIO, Core Image and Accelerate are used only in thin layers at the edges: PDF input/output, JPEG decoding/encoding, and fast paths for heavy operations. Those layers can be swapped out without touching the algorithms.

Builds of the full app happen on a Mac, both locally and on GitHub Actions macOS runners.

**Developing on Linux:** the Swift 6.0 toolchain (e.g. the `swift:6.0` Docker image) builds the package and runs the core tests. On Linux, the CLI reads and writes only PGM/PPM images. Page images can be pulled out of a PDF for testing with `pdfimages -j` and converted to PPM.

---

## 2. Architecture

One Swift package plus an Xcode app project:

```
score-prep/
├── Package.swift
├── Sources/
│   ├── ScorePrepCore/      # Pure Swift, no Apple frameworks: pixel buffers, binarisation,
│   │                       # staff detection, curve fitting, warp-field construction, reports
│   ├── ScorePrepPlatform/  # macOS: PDFKit/ImageIO I/O, Core Image/vImage remap and
│   │                       # morphology, JPEG re-encoding
│   └── score-prep/         # Command-line tool (swift-argument-parser): straighten-image,
│                           # analyze, synth; whole-PDF straighten in M2
├── App/ScorePrep/          # SwiftUI app (Xcode project), uses the package's libraries
├── Tests/
│   ├── ScorePrepCoreTests/     # Runs on Linux and macOS
│   └── ScorePrepPlatformTests/ # macOS only
├── TestData/               # Licensed sample scans (PDF)
└── plan.md
```

**Processing pipeline.** Each operation is a step that takes a document and returns a new one. The original file is never modified.

```
load PDF → [straighten] → [remove artifacts] → [number pages] → [lay out: folder | tablet] → write PDF(s)
```

Each step records what it did to each page (angle, warp size, fallback used, warnings). That record feeds the CLI report and the app's page list.

---

## 3. What the sample files show

The sample scans are in `TestData/`. SMC buys licences for all the music it uses, which allows copies for annotation, so these files are kept in the repository as test data. More samples will be added.

**`SMC_Fall_2026_marked_music_part_1.pdf`** (55 pages)

- **Source:** Brother MFC-L8900CDW scanner. Each page is a single 1648 × ~2134 px, 200 dpi RGB JPEG. Page size is 593 × 768 pt.
- **Tilt:** every music page is tilted 0.25–0.95°, all in the same direction.
- **Splay:** on about 8 pages (16, 17, 19, 20, 21, 26, 28, 29), the top and bottom of the page differ in tilt by 0.3–0.5°.
- **Bending:** the right half of a page is often tilted about 0.2° more than the left, so the lines curve slightly. Rotation alone can't fix this.
- **No staves:** page 1 is a typed program. The music pages carry pencil or colour annotations (breath marks, vowel changes, "S A T B" labels), which have to survive processing.

**`SMC_Spring_2026_Pavane_re-marked.pdf`** (10 pages)

- **Source:** the same scanner, but re-saved through macOS Quartz. Each page is a 1648 × ~2134 px, 200 dpi JPEG with an embedded ICC colour profile, which has to be kept on output. Page size is 593 × 765 pt.
- **Tilt:** music pages are tilted +0.1° to +0.8°, the opposite direction to the Fall file. The program must not assume a direction.
- **Bending:** on several pages (1, 3, 6, 7) the left and right halves differ by about 0.4°, more than in the Fall file.
- **Short staves:** page 1 has an indented first system with short staves.
- **No staves:** page 10 is a handwritten page of French pronunciation notes.

---

## 4. Features

### Feature A — Straighten staff lines (**Planned**, first milestone)

**Goal:** make every staff line horizontal and straight, whether the page is rotated, splayed or slightly curved. Notes, lyrics and handwriting must move with the staves around them.

**Algorithm**

1. **Extract.** Get the page's image XObject directly from the PDF, without re-rendering, so there is no generational loss beyond one final JPEG re-encode. If a page has more than one image or vector content, fall back to rendering it at its native dpi.
2. **Binarise.** Convert to grayscale and threshold adaptively (Sauvola or Otsu), so faint pencil doesn't turn into noise.
3. **Measure the staff.** Build a vertical run-length histogram. The most common black run gives the line thickness, and the most common white run gives the gap between lines.
4. **Isolate staff lines.** Use a horizontal morphological opening with a kernel several staff gaps long. This removes noteheads, stems, text and most handwriting.
5. **Trace lines.** Split the page into about 30 vertical strips. In each strip, find the line centres with a projection profile, then link them across strips into lines. Group the lines into 5-line staves using the gap measured in step 3.
6. **Fit.** Fit each line with a low-order curve `y(x)`, quadratic by default. Reject outliers such as beams or slurs that survived step 4.
7. **Global rotation.** Rotate the page by the median angle across all lines. This keeps stems, barlines and text upright.
8. **Residual vertical warp.** After rotation, build a smooth field `dy(x, y)` that moves each fitted line to a constant height. Interpolate smoothly between staves and extend to the margins, clamped and tapered so the page edges don't swing about.
9. **Remap.** Resample with bicubic or bilinear interpolation and a white background, in full colour.
10. **Check and fall back.** If too few lines are found, the fit residual is high, or the warp exceeds a limit, fall back to rotation only, or leave the page unchanged. Flag the page in the report either way.
11. **Write.** Replace the page image (JPEG, quality setting), keeping the page size, dpi and document metadata.

**Pages without staves** (like page 1): leave them unchanged by default. A later option can straighten them using text lines instead.

**Tasks**

**Changes made during M1:**

- **Rough angle first (step 4):** the horizontal opening now follows a rough page angle, estimated from all ink. Without this, horizontal runs along a staff line are too short to survive the opening on pages tilted more than about 3°.
- **Extend past traced ends (step 8):** where a staff extends beyond the part that could be traced, the warp continues along the staff's end tangent, capped at ±½ staff space. Previously it was held constant, which left a slight bend at line ends.
- **Plausibility limit (step 10):** the limit is 3 staff spaces, measured over traced parts only. Strongly splayed pages (Fall p. 16) need about 1.5 staff spaces of correction.

**Tasks**

- [x] Package skeleton: `ScorePrepCore`, `ScorePrepPlatform`, CLI target, test target, CI (Linux core tests and macOS full build, both green)
- [x] `Raster` (gray/RGB) and `BitMask` types, PGM/PPM reading and writing
- [x] Synthetic test-page generator (`SyntheticPage`): staves with notes, stems, beams, barlines and lyric-like text, with known rotation, splay and bow
- [x] Staff-measurement step (line thickness and gap from run lengths)
- [x] Staff-line isolation (opening along the rough page angle, plus thickness filter)
- [x] Strip-based line tracing and grouping into staves
- [x] Robust curve fitting with outlier rejection
- [x] Global-rotation estimate
- [x] Residual warp-field construction and margin handling
- [x] Remap: pure Swift bilinear, parallel across rows. About 0.3 s per page in release builds, so a Core Image/vImage fast path is **deferred** until it's needed
- [x] Confidence checks, fallbacks and per-page report
- [ ] PDF I/O: extract page JPEGs, replace page images, keep metadata and ICC profiles *(M2, macOS)*
- [~] CLI: `straighten-image`, `analyze` and `synth` done. Still to do: `score-prep straighten in.pdf -o out.pdf [--pages 2-55] [--rotate-only] [--debug DIR] [--jpeg-quality 90]` *(M2)*
- [x] Debug output: overlay of traced points (red) and fitted lines (blue)
- [x] Validation on both sample files (see results below)
- [ ] Regression tests on real scans (needs the M2 PDF reader, so they'll run on macOS)
- [x] Performance: 65 pages in about 21 s on 2 cores, including image file I/O. Pages are independent, so M2 will process them in parallel

**M1 results on the sample scans**

Measured with `score-prep analyze`. "Bend" is the peak-to-peak vertical excursion of a staff's lines.

| | Before | After |
|---|---|---|
| Worst staff angle (anywhere along a staff) | 2.17° | 0.08° |
| Median page's worst staff angle | 0.96° | 0.03° |
| Worst bend | 31 px | 0.54 px |
| Median page's worst bend | 15.7 px | 0.22 px |

- All 63 music pages were straightened. Both pages without staves (Fall p. 1, Pavane p. 10) were left unchanged.
- The worst remaining angle exceeds the original 0.05° target on 12 pages (0.053–0.080°). Their bends are all under 0.6 px, which is at the level of the measurement noise (fit RMS 0.3–0.7 px) and not visible. **Revised target:** worst angle < 0.1° and bend < 1 px.

### Feature B — Page numbers (**Preliminary**)

Make sure every page of the distributed packet has a page number.

*Details to come from Steve.* Open questions:

- Should packet numbers replace, sit next to, or only fill in for the publisher's own page numbers (many scans already have one, e.g. "4", "21", "9")?
- Position (outer corner? top or bottom?), font and size.
- Should blank pages inserted for folder layout (Feature C) be numbered?
- Should page numbers be detected on the scan (OCR via Vision) so pages that already have them can be skipped?

- [ ] Gather requirements
- [ ] Design

### Feature C — Folder and tablet layouts (**Preliminary**)

Make two versions from the same processed pages:

- **Folder version:** insert blank pages so that odd-numbered pages fall on the right-hand side when printed double-sided and put in a folder.
- **Tablet version:** the same pages with no inserted blanks.

*Details to come from Steve.* Open questions:

- What decides where a blank goes? For example: each piece starts on a right-hand page; a piece's page turns stay where the publisher put them; or a manual marker per page.
- How are piece boundaries known: detected automatically, taken from the program page, or marked in the app?
- Should the blank pages carry text such as "This page intentionally left blank"?
- How does this interact with page numbering (Feature B)?

- [ ] Gather requirements
- [ ] Design

### Feature D — Before/after image diff preview (**Preliminary**)

In the app, compare a page before and after processing, modelled on the image diff added to GitUp in [PR #748](https://github.com/git-up/GitUp/pull/748). That PR adds a **swipe** comparison: the two images are overlaid and a draggable divider shows the original on one side and the result on the other. Images load in the background, with a spinner, so the UI never stalls.

Initial idea for score-prep:

- A page-thumbnail sidebar with a status badge per page (straightened, fallback, skipped).
- A main view in **swipe** mode, with a draggable vertical divider. Zoom and pan stay linked between the two sides.
- An optional overlay of the detected staff lines.
- Possible later modes: side-by-side, onion skin (opacity slider), difference.

*Details to come from Steve.*

- [ ] Gather requirements
- [ ] Design

### Feature E — Remove scanning artifacts (**Preliminary**)

Clean up scan defects such as dark borders and edge shadows, punch holes, specks, grey or yellowed backgrounds, and bleed-through from the back of the page, without removing wanted annotations.

*Details to come from Steve:* which artifacts matter most, and how cautious the tool must be around pencil markings.

- [ ] Gather requirements
- [ ] Design

### Feature F — Re-create text-only pages as PDF text (**Preliminary**)

Pages that contain only text, such as a concert program page (Fall file, page 1), are replaced with real PDF text instead of a scanned image. The result is sharp at any zoom, searchable, and smaller.

*Details to come from Steve.* Open questions:

- How should text-only pages be detected: automatically (no staves found, mostly text according to Vision), or marked by hand in the app?
- How closely must the layout and fonts follow the original: faithful reproduction, or a clean re-typeset in a house style?
- What happens to handwriting on such pages (e.g. Pavane page 10): keep it as an image, leave the page as a scan, or something else?
- Should an editable text step come between OCR and output, so mistakes can be fixed?

- [ ] Gather requirements
- [ ] Design

### Feature G — Re-create hard-to-read lyrics as PDF text (**Preliminary**)

Where lyrics on a scan are hard to read (faint, broken or blurred print), erase the scanned lyric text and put sharp PDF text in its place, keeping each syllable lined up under its note.

*Details to come from Steve.* Open questions:

- Should problem lyrics be detected automatically (OCR confidence, stroke quality), or chosen by hand?
- How much manual correction is expected? Lyric OCR has trouble with hyphenated syllables, extender lines and non-English text, so this will probably need an edit-and-review UI.
- Fonts and sizes: match the original engraving, or use a single house font?
- How should pencil marks that overlap the lyrics be handled?

- [ ] Gather requirements
- [ ] Design

---

## 5. The app (scope grows with the features)

- [ ] SwiftUI document-based app: open a PDF, show the page list with per-page results, run the pipeline, export
- [ ] Settings per run (pages, rotate-only, JPEG quality); later per-feature options
- [ ] Processing runs in the background with progress shown, and can be cancelled
- [ ] Before/after preview (Feature D)
- [ ] Export the folder and tablet versions (Feature C)
- [ ] Signing and notarisation for distribution

---

## 6. Testing strategy

- **Synthetic pages with known distortions:** generated staves warped by set amounts. Tests check that the recovered geometry matches within tolerance. These run on Linux and macOS.
- **Real scans:** the licensed sample PDFs in `TestData/`. Tests check the remaining tilt and curvature on every music page after processing, and that pages without staves are left unchanged.
- **Measurement tool:** the same tilt and curvature measurement used in section 3, run on the output, serves as a regression metric.
- **Manual review:** debug overlays and, later, the swipe preview.

---

## 7. Milestones

1. **M1 — Core algorithm:** package skeleton, synthetic tests, straightening working on raw images. *(Linux and macOS)* **Done 2026-12-14** (CI green on Linux and macOS).
2. **M2 — CLI:** PDF in, PDF out, report, debug overlays; validated on the sample file.
3. **M3 — App shell:** open, process, preview (basic before/after), export.
4. **M4+ — Preliminary features:** B, C, D (full), E, F, G, in an order chosen once their requirements are written up.

---

## 8. Decisions log

| Date | Decision |
|---|---|
| 2026-12-14 | Project named **score-prep**. Target platform is macOS. |
| 2026-12-14 | Language changed from Rust (CLI-only plan) to **Swift**: a native Mac UI, plus PDFKit, ImageIO, Core Image and Accelerate. Algorithms stay in a framework-free core so they can be tested on Linux. |
| 2026-12-14 | Straightening model: global rotation plus a smooth residual vertical warp fitted to the staff lines. This handles tilt, splay and curvature. |
| 2026-12-14 | The original PDF is never modified. Output goes to new files. |
| 2026-12-14 | Licensed sample scans are committed to `TestData/` (plain git; switch to Git LFS if the folder grows past ~100 MB). |
| 2026-12-14 | Tests use Swift Testing (`import Testing`). CI runs the core tests on Linux (`swift:6.0` container) and everything on macOS 15. |
| 2026-12-14 | Straightening target revised to worst angle < 0.1° and bend < 1 px. A 0.05° angle limit is below the measurement noise on real scans. |
