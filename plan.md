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
| JPEG decoding and encoding, color management | ImageIO, built in | Third-party crates |
| Fast image maths (warps, morphology, histograms) | Accelerate (vImage, vDSP), Core Image on the GPU | Fast, but by hand or with crates |
| Distribution | One signed `.app` built in Xcode | Two toolchains, an FFI bridge and more complicated signing |

A Rust core with a Swift UI would work, but it adds a build bridge and a second language with little gain, since Apple's frameworks already cover PDFs, images and fast pixel processing.

**Minimum OS:** the package (core library and CLI) supports macOS 14 and later. The app targets macOS 27, the version on Steve's Mac (see section 5, "Distributing to others").

### Keep the core portable

The image-analysis algorithms (staff detection, line fitting, building the warp field) will be written in plain Swift over a simple grayscale pixel-buffer type, with no Apple framework imports. This has two benefits:

- The algorithms can be built and unit-tested on Linux (`swift test`), so development can also happen away from a Mac.
- PDFKit, ImageIO, Core Image and Accelerate are used only in thin layers at the edges: PDF input/output, JPEG decoding/encoding, and fast paths for heavy operations. Those layers can be swapped out without touching the algorithms.

Builds of the full app, and the macOS-only tests, run locally on a Mac. CI on GitHub Actions runs only the Linux core tests.

**Developing on Linux:** the Swift 6.0 toolchain (e.g. the `swift:6.0` Docker image) builds the package and runs the core tests. On Linux, the CLI reads and writes only PGM/PPM images. Page images can be pulled out of a PDF for testing with `pdfimages -j` and converted to PPM.

---

## 2. Architecture

One Swift package plus an Xcode app project:

```
score-prep/
├── Package.swift
├── Sources/
│   ├── ScorePrepCore/      # Pure Swift, no Apple frameworks: pixel buffers, binarization,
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

The sample scans are in `TestData/`. SMC buys licenses for all the music it uses, which allows copies for annotation, so these files are kept in the repository as test data. More samples will be added.

**`SMC_Fall_2026_marked_music_part_1.pdf`** (55 pages)

- **Source:** Brother MFC-L8900CDW scanner. Each page is a single 1648 × ~2134 px, 200 dpi RGB JPEG. Page size is 593 × 768 pt.
- **Tilt:** every music page is tilted 0.25–0.95°, all in the same direction.
- **Splay:** on about 8 pages (16, 17, 19, 20, 21, 26, 28, 29), the top and bottom of the page differ in tilt by 0.3–0.5°.
- **Bending:** the right half of a page is often tilted about 0.2° more than the left, so the lines curve slightly. Rotation alone can't fix this.
- **No staves:** page 1 is a typed program. The music pages carry pencil or color annotations (breath marks, vowel changes, "S A T B" labels), which have to survive processing.

**`SMC_Spring_2026_Pavane_re-marked.pdf`** (10 pages)

- **Source:** the same scanner, but re-saved through macOS Quartz. Each page is a 1648 × ~2134 px, 200 dpi JPEG with an embedded ICC color profile, which has to be kept on output. Page size is 593 × 765 pt.
- **Tilt:** music pages are tilted +0.1° to +0.8°, the opposite direction to the Fall file. The program must not assume a direction.
- **Bending:** on several pages (1, 3, 6, 7) the left and right halves differ by about 0.4°, more than in the Fall file.
- **Short staves:** page 1 has an indented first system with short staves.
- **No staves:** page 10 is a handwritten page of French pronunciation notes.

**Seven more files added 2026-12-14** (668 pages, 733 in total with the two above). They add three things the first two files didn't have:

- **300 dpi scans:** both `SMC Fall 2023 … part 1/2` files are 2480 × ~3215 px, 300 dpi JPEG.
- **1-bit black-and-white pages:** 81 of the 178 pages in `SMC Fall 2025 marked music.pdf` are 1-bit bilevel images (Flate, not JPEG), mixed in with color JPEG pages in the same PDF. **M2 must read and write these**; writing them back as 1-bit keeps the file small.
- **Faint, thin engraving:** some publications (e.g. *For Good*, *Splendor* and *Gloria* in the spring files) have 1-px staff lines at gray ≈ 190–225, close to the paper. These drove most of the detection changes listed under Feature A.
- **Text-only pages:** 8 pages in total (program pages, repertoire lists, a pronunciation guide, a contents page, Pavane's French notes). Straightening correctly leaves them unchanged; they are candidates for Feature F.
- Tilt ranges up to 4.0° (Fall 2025 p. 84).

---

## 4. Features

### Feature A — Straighten staff lines (**Done**, milestones M1 and M2)

**Goal:** make every staff line horizontal and straight, whether the page is rotated, splayed or slightly curved. Notes, lyrics and handwriting must move with the staves around them.

**Algorithm**

1. **Extract.** Get the page's image XObject directly from the PDF, without re-rendering, so there is no generational loss beyond one final JPEG re-encode. If a page has more than one image or vector content, fall back to rendering it at its native dpi.
2. **Binarize.** Convert to grayscale and threshold adaptively (Sauvola or Otsu), so faint pencil doesn't turn into noise.
3. **Measure the staff.** Build a vertical run-length histogram. The most common black run gives the line thickness, and the most common white run gives the gap between lines.
4. **Isolate staff lines.** Use a horizontal morphological opening with a kernel several staff gaps long. This removes noteheads, stems, text and most handwriting.
5. **Trace lines.** Split the page into about 30 vertical strips. In each strip, find the line centers with a projection profile, then link them across strips into lines. Group the lines into 5-line staves using the gap measured in step 3.
6. **Fit.** Fit each line with a low-order curve `y(x)`, quadratic by default. Reject outliers such as beams or slurs that survived step 4.
7. **Global rotation.** Rotate the page by the median angle across all lines. This keeps stems, barlines and text upright.
8. **Residual vertical warp.** After rotation, build a smooth field `dy(x, y)` that moves each fitted line to a constant height. Interpolate smoothly between staves and extend to the margins, clamped and tapered so the page edges don't swing about.
9. **Remap.** Resample with bicubic or bilinear interpolation and a white background, in full color.
10. **Check and fall back.** If too few lines are found, the fit residual is high, or the warp exceeds a limit, fall back to rotation only, or leave the page unchanged. Flag the page in the report either way.
11. **Write.** Replace the page image (JPEG, quality setting), keeping the page size, dpi and document metadata.

**Pages without staves** (like page 1): leave them unchanged by default. A later option can straighten them using text lines instead.

**Changes made during M1:**

- **Rough angle first (step 4):** the horizontal opening now follows a rough page angle, estimated from all ink. Without this, horizontal runs along a staff line are too short to survive the opening on pages tilted more than about 3°.
- **Extend past traced ends (step 8):** where a staff extends beyond the part that could be traced, the warp continues along the staff's end tangent, capped at ±½ staff space. Previously it was held constant, which left a slight bend at line ends.
- **Plausibility limit (step 10):** the limit is 3 staff spaces, measured over traced parts only. Strongly splayed pages (Fall p. 16) need about 1.5 staff spaces of correction.

**Changes made while validating on all 733 pages (2026-12-14):**

- **Ink threshold (step 2):** anything at least 55 levels darker than the paper (median gray) counts as ink, capped at 215, as well as anything below Otsu's threshold. Thin, light staff lines at gray ≈ 190 were falling just above Otsu's threshold (≈ 189).
- **False staves rejected (step 5):** a group of lines whose individual slopes differ by more than 0.25° (hairpins, slurs) is not a staff. A 4-line staff shorter than half the page's typical staff length is dropped. Both kinds were being used to plan the warp.
- **Sub-pixel line centers (step 5):** line centers are weighted by gray level (the line's pixels plus one row each side) rather than by mask pixels.
- **Lines land on whole pixel rows (step 8):** within each staff, the warp is adjusted by up to ±0.5 px so each line's center falls exactly on a pixel row. Without this, a line that landed between rows was spread over two at half strength, and faint 1-px lines visibly faded. Now they come out crisper than in the tilted scan.
- **Refinement pass:** the page is analyzed again after the first correction (on a gray preview), and a second, small correction is computed. Staves the first pass couldn't trace (bowed staves with dense beaming, e.g. Spring 2026 p. 81, where 4 of 12 were missed) are found on the nearly level page. Both corrections are combined and the scan is **resampled once**. The refinement is used if the second pass finds at least half as many staves as the first; a staff it misses keeps its first-pass correction. This roughly doubles processing time (≈ 0.8 s per 200-dpi page).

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
- [x] Remap: pure Swift bilinear, parallel across rows; chains of corrections are combined into one resample. About 0.3 s per page in release builds, so a Core Image/vImage fast path is **deferred** until it's needed
- [x] Confidence checks, fallbacks and per-page report
- [x] PDF I/O: extract page JPEGs, replace page images, keep metadata and ICC profiles *(M2, macOS)*
- [x] PDF I/O for 1-bit bilevel page images (Fall 2025): read, straighten as gray, write back as 1-bit *(M2)*
- [x] CLI: `straighten in.pdf -o out.pdf [--pages 2-55] [--rotate-only] [--debug DIR] [--jpeg-quality 50] [--json] [--jobs N]`; `analyze` also reads PDFs *(M2)*
- [x] Debug output: overlay of traced points (red) and fitted lines (blue)
- [x] Validation on both sample files (see results below)
- [x] Validation script `Scripts/validate_scans.py`: straightens every PDF with `score-prep straighten`, re-measures the written PDFs with `score-prep analyze`, and writes `Validation/results.csv` and `Validation/summary.md` (no poppler since M2)
- [x] Validation on all 9 sample files, 733 pages (see results below)
- [x] Regression tests on real scans in `swift test` (macOS, `ScorePrepPlatformTests`): Pavane pp. 1 and 10, skipped when the LFS files aren't downloaded. Plus a synthetic 4-page PDF (color JPEG, blank, 1-bit, vector-only)
- [x] Performance: 65 pages in about 21 s on 2 cores, including image file I/O. M2 processes pages in parallel: 178 pages in 11.5 s on 8 cores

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

**Results on all 9 sample files (733 pages, 2026-12-14)**

From `Scripts/validate_scans.py`; full per-page results in `Validation/`.

| | First run (M1 algorithm) | After the changes above |
|---|---|---|
| Pages straightened | 643 (81 1-bit pages could not be read) | 725 |
| Pages left unchanged | 9 | 8 (all text-only, correctly) |
| Median page's worst angle after | 0.035° | 0.007° |
| Worst angle after | 1.49° | 0.19° |
| Median page's worst bend after | 0.26 px | 0.05 px |
| Worst bend after | 5.1 px | 1.28 px |
| Pages missing the target | 41 | 6 |

The 6 remaining pages (Spring 2026 p. 100; spring 25 part 2 pp. 6, 12, 18, 77, 94) are at 0.11–0.19° and 0.6–1.3 px, on one staff each. They are all faint, thin engravings, where the measurement itself is least reliable; their overlays look straight. Run time is about 10 min for 733 pages on 2 cores.

**M2: whole-PDF processing (2026-12-14)**

How it works:

- **Reading:** each page's content stream is scanned with `CGPDFScanner`. A page that draws exactly one image (and nothing else) is processed; the image's data is taken from the PDF as is (JPEG bytes unchanged; Flate decoded). Anything else (text, vector art, several images, masks, JPEG 2000, CMYK) is reported as *unsupported* and copied unchanged. All 733 sample pages are single images.
- **Decoding** happens in the image's own color space, so no color conversion takes place.
- **Writing** uses a Quartz PDF context. Quartz embeds JPEG data unchanged, so untouched pages keep their original bytes and straightened pages are compressed once. Page boxes and the image's placement (so its dpi) are kept; color profiles are kept (untagged RGB is written as sRGB); 1-bit pages are written as 1-bit Flate; Creator, Title, Author, Subject and Keywords are copied. The output is written to a temporary file and moved into place; the output may not be the input.
- **Not carried over** (warned about if present; none of the samples have them): bookmarks, forms, page labels, XMP metadata. Producer and dates are set by Quartz. /Rotate is baked into the page.

**JPEG quality.** The scanner's JPEGs are low quality (≈ libjpeg 37–55). ImageIO's scale differs from libjpeg's: 0.9 ≈ libjpeg 95 and nearly tripled the file size (Pavane 2.7 → 7.6 MB). The default is **50** (≈ libjpeg 79): re-encoding then changes the image by ≈ 45 dB PSNR, which is invisible, and JPEG pages grow by about 50%. 1-bit pages stay the same size.

**Results on all 733 pages,** with "after" measured on the PDF actually written:

| | M1 (measured on the uncompressed image) | M2 (measured on the output PDF) |
|---|---|---|
| Pages straightened / unchanged | 725 / 8 | 725 / 8 |
| Median page's worst angle after | 0.007° | 0.009° |
| Worst angle after | 0.19° | 0.18° |
| Median page's worst bend after | 0.05 px | 0.06 px |
| Worst bend after | 1.28 px | 1.17 px |
| Pages missing the target | 6 | 7 |
| Run time | ≈ 10 min (2 cores) | 1.6 min (8 cores) |
| Total size | 183 MB in | 254 MB out |

The 7 misses (Fall 2026 part 2 p. 4; Spring 2026 p. 106; spring 25 part 2 pp. 6, 12, 71, 90, 94) are all faint engravings at 0.10–0.18°. At quality 90, pp. 71 and 90 pass; side-by-side renders at 50 and 90 look identical, so the difference is measurement noise from re-encoding faint lines.

### Feature B — Page numbers (**Done**, merged into `main` 2026-12-17)

Make sure every page of music in the distributed packet has a page number.

**Requirements from Steve (2026-12-15):**

- **Numbers are per song, not per packet.** Each song is numbered from its own first page, as the publisher numbered it.
- **Most songs already have page numbers**, but some are missing (lost in scanning, e.g. cropped off). Others are not where we want them.
- **Every page of music has a page number, except a song's title page.**
- **Preferred position: top of the page, outer corner.** Upper right on odd-numbered pages, upper left on even-numbered pages.

**Examples** (Steve to add, using the scan abbreviations in `CLAUDE.md`):

*Page numbers are 1-based like people use, not 0-based like computers use.*

- Some songs have measure numbers above the staff. These should not be confused with page numbers.
	- fa23-1 pp.6-56
	- fa25 pp.2-13, pp.54-62
- Pages with missing or cut off page numbers:
	- fa25 p.106
	- fa26-2 p.23, p.29
	- sp25-1 p.17, p.19, pp.21-25 (These are especially tricky because there is a bar number above the staff that could be mistaken for a page number.)
- Pages with the page number at the bottom:
	- sp25-1 p.18, p.20, pp.26-28
- Cover pages with no page number (this is acceptable):
	- fa25 p.108
	- fa26-2 p.1, p.8
- Cover pages with a page number (this is also acceptable):
	- fa26-2 p.22, p.60
- Sometimes we insert pages where there is a repeat in order to keep sings from having to turn pages backward. This can cause our rule requiring published even-numbered pages to be on the left and odd-numbered pages to be on the right to be broken. We have to accept that rule breakage.
	- fa25 pp.115-131 (Note: the person who initially marked the music hand-wrote letter suffixes. We will renumber the pages from the first inserted page to the end of the song. Old:New page numbers are 9A:10, 10:11, 11:12, 11A:13, 12:14, 13:15, 14:16, 15:17, 15A:18, 16:19, 17:20, 16A:21, 17A:22, 15B:23, 18:24, 19:25, 20:26, 21:27, 22:28 *We aren't concerned with the page number on the pronunciation guide.*)
	- fa25 pp.151-157 (This is another case where we will renumber pages.)
	

*To come.*

**Analysis of the examples (2026-12-16)**

Looked at each example page, plus an OCR survey of the top and bottom edges of all 733 pages (Apple Vision).

What the scans show:

- **Where numbers are printed.** Most publishers put them at the top outer corner, as we want. Exceptions: the Carus *Te Deum* (sp25-1 pp. 16–28) prints them at the **bottom** outer corner; some publishers also repeat the page number in a footer with the catalog number (fa25 pp. 55–56: "1304-5", "1304-6").
- **Bar numbers look like page numbers.** On almost every page the first system starts with a bar number above the staff at the left (fa23-1 p. 7: "19"; fa25 p. 3: "22"). On even pages that is the same corner as the page number. What tells them apart: the page number is nearer the page edge and above everything else, and page numbers go up by one per page while bar numbers jump by the number of bars on a page.
- **Missing and cut-off numbers.** fa25 p. 106 ("13" cut off at the right edge), fa26-2 p. 23 (p. 4, no number) and p. 29 (only the "0" of "10" left). sp25-1 p. 17 (the *Te Deum*'s p. 4) has none, and p. 25's bottom "12" is half cut off.
- **Inserted repeat pages** are photocopies of an earlier page with a hand-written letter after the printed number, and also after the rehearsal numbers in boxes (fa25 p. 116: "9A" and box "56A"). Some are hand-numbered only (fa25 p. 153: "25A"). Because they are copies, the program could recognize them by comparing them with the song's earlier pages.
- **Title pages** sometimes carry a number (fa26-2 p. 22: "3"; p. 60: "2"), so a song's first numbered page is often 2 or 3, not 1.
- **A song can start part-way through a publication:** fa26-2 p. 38 has no title page and starts at printed p. 5.
- **Clues to song boundaries:** title pages; a barcode, publisher's address or copyright block on a song's first or last page (fa26-2 p. 37); running footers with the song's title ("HANUKAH FANTASY – SATB", "IT'S BEGINNING TO LOOK LIKE CHRISTMAS – SAB"); the page number sequence restarting. Multi-movement works have movement headings in the middle of a song (fa23-1 p. 30: "IV. Veni, Sancte Spiritus").

What this means for reading the existing numbers:

- **Vision alone is not enough.** On whole pages it found a number confirmed by a neighboring page on only 268 of 733 pages. On cropped corners it still skipped clearly printed lone digits (fa26-2 p. 24: a clean "5" in an empty corner, nothing returned even when cropped tightly and enlarged). Vision tends to ignore single characters.
- **Likely approach (to design):** find small isolated marks in the margins ourselves, read them (Vision where it works, otherwise matching against digits already read in the same song, which share a font), then fit each song's sequence (+1 per page) so the gaps fill themselves in. A bar number or a misread then shows up as breaking the sequence. Everything stays editable in the app.

**Answers from Steve (2026-12-16):**

- **sp25-1 pp. 19 and 21–24** have cut-off page numbers (at the bottom), not missing ones; p. 17 has none.
- **Bottom numbers** (sp25-1) are left as they are; a number is added at the top.
- **Renumbered repeats** (fa25 pp. 115–131, 151–157): the hand-written letter after a page number is whited out; hand-written letters in rehearsal boxes ("56A") stay. The new number follows the placement rule (odd upper right, even upper left). Where the new number's corner differs from the old number's (new number odd on a page printed with an even number, or the reverse), the old number is whited out.
- **Multi-movement works** are one song, numbered straight through as the publisher did.
- **Songs that start part-way through a publication** (fa26-2 p. 38, printed p. 5) keep the publisher's numbering.
- **Song boundaries:** not always easy to tell. Most songs have a title page; style changes, a final barline, and publishing information or a barcode at the bottom of the last page are clues; some songs have no title page (fa26-2 p. 38). The program does its best and shows the boundaries in a way that is easy to edit.

Style of added numbers (Steve, 2026-12-16):

- **Font:** match the publisher's as nearly as possible. It needn't be exact, just close enough not to draw attention. Size and distance from the edges are taken from the song's own printed numbers (fallback: the packet's).
- **Inner corner:** a number at the top in the inner corner is always moved to the outer corner, and the old one whited out.
- **Blank pages** inserted for folder layout (Feature C) get no number.

**Design, step B1: find the existing numbers (no changes to pages)**

Built first because it doesn't depend on the open questions. Output is a report (CLI `score-prep page-numbers in.pdf`), later the app's song list.

1. **Find marks** (`ScorePrepCore`, `MarginMarks`): connected ink components in the band above the first staff and below the last, grouped into tokens (digits side by side), kept if they are digit-sized (relative to the staff space) and isolated (no other ink close around them). Components touching the image edge are ignored.
2. **Read marks** (`ScorePrepPlatform`, `PageNumberReader`): all of a page's tokens are pasted into one image, one per row, each after a typeset "p.", and read by Vision in one request. (Vision ignores a lone digit but reads "p. 5".) A token reads as a number with an optional letter: "9", "9A".
3. **Fit sequences** (`ScorePrepCore`, `PageNumberSequencer`): dynamic programming over the pages picks at most one candidate per page so that chosen numbers go up by one from page to page (a gap of up to two unreadable pages is allowed if the numbers skip accordingly), with a lettered or repeated number allowed as an inserted repeat. Candidates near the outer top corner or the bottom score higher; a candidate that links to nothing is dropped, so stray bar numbers fall out.
4. **Songs:** each linked run is a song. A page just before a run with no number of its own is the song's title page. Pages in a run's gaps get inferred numbers. From a song's first lettered or repeated page to its end, pages are renumbered consecutively (Steve's rule above).
5. **Report** per page: song, printed number and where, the number it should carry, and how it was decided (found / inferred / renumbered / title page / unknown).

Validation: Steve's examples (fa25 p. 106 → 13; fa26-2 p. 23 → 4, p. 29 → 10; sp25-1 p. 17 → 4; the fa25 renumbering table; fa26-2 p. 38 starting at 5; title pages fa25 p. 108, fa26-2 pp. 1, 8, 22, 60).

**B1 results (2026-12-16)**

All of Steve's examples come out as described, and are regression tests (`Tests/ScorePrepPlatformTests/PageNumberScanTests.swift`, skipped without the LFS files): fa25 p. 106 → 13 and the whole renumbering table (pp. 116–134 → 10–28, including "11A" on p. 119, which Vision can't read); fa26-2 pp. 23 and 29 → 4 and 10, p. 38 starting a song at 5, title pages pp. 1 and 8, p. 22 and p. 60 keeping their printed 3 and 2; sp25-1 title page p. 16, p. 17 → 4, the bottom numbers of pp. 18–28; sp25-2 p. 1 read as its printed 4 (pp. 1–7 → 4–10) and p. 81 starting a song at 3; no bar numbers taken for page numbers on fa23-1 pp. 6–56 and fa25 pp. 2–13, 54–62.

On all 733 pages (about 17 s), 54 songs (updated 2026-12-16 after the sp25-2 p. 1 fix below):

| Status | Pages | Meaning |
|---|---|---|
| found | 583 | printed number read and kept |
| inferred | 77 | no readable number; worked out from the song's other pages |
| renumbered | 24 | inserted repeats and the pages after them (fa25 only) |
| guessed | 7 | unnumbered pages at the end of a song, guessed to continue it (check) |
| title page | 30 | |
| no music | 8 | text pages |
| unknown | 4 | left for a person (below) |

Left as unknown: fa23-2 pp. 18–21 (a song numbered by hand with circled ①–④, which aren't read; claiming them for the next song, which starts at printed 8, would have been wrong).

**sp25-2 p. 1 (2026-12-16):** the printed "4" in the top-left corner was found by `MarginMarks` but read as nothing by Vision. It is small (16 px) with a heavy upright and a faint thin diagonal, so Vision saw "+" or nothing; the paper was already white, so contrast wasn't the cause. A corner mark that doesn't read in the batch or alone now gets a third try with the ink thickened by half a pixel (each pixel halfway to the darkest of its 3 × 3 neighbors), only as a last try, so other digits aren't thickened. Then pp. 1–6, previously unknown, become 4–9 (p. 7 is printed 10). Across all 733 pages only pages that were inferred, guessed or unknown changed, all to a printed number that agrees with them, among them sp25-2 p. 81, which now starts Over the Rainbow at its printed 3 (it was guessed to continue For Good, whose last page, p. 80, has the barcode). Regression test `spring2025part2`.

How it works, and what was learned building it:

- **Vision and lone digits:** Vision returns nothing for a lone digit, but reads it after a typeset word. "p." didn't work (read as Cyrillic "р", so the digit came back Cyrillic too, even with the language set to English); "Page" does. Faint gray digits next to the black prefix were skipped until each crop's contrast was stretched. A mark that still doesn't read in the batch is read again on its own if it is near a corner, then once more with the ink thickened. Vision calls block, so they run on a dispatch queue: run inside a task group, 8 pages at once deadlocked the concurrency thread pool.
- **Hand-written letters** ("9A") are much taller than the printed digits; read as one mark, the digits shrink and only the letter is read. Marks are also offered split into runs of similar height, and a lone letter A–D just right of a number becomes its suffix.
- **Sequencing rules** (each added after a real failure): a link between a top and a bottom number costs extra; a link implying an unread repeat ("11", ?, "12") needs the earlier number to be part of a run already, both in the same band, and the numbering to continue afterwards; a lettered page can't start a song; a 2 or 3 alone in the outer top corner may stand alone (2-page songs); a song claims unnumbered pages before its first number only if they fit (at most two, or exactly pages 1 to n − 1); up to three unnumbered pages after a song's last number are "guessed" to continue it.
- **Not used yet:** comparing inserted repeats with the song's earlier pages (they are photocopies), and running footers with the song's title. Either could make song boundaries and repeats more certain.

Answered from the B1 results (Steve, 2026-12-16):

- fa25 pp. 151–157: p. 151 starts a new song with no title page, so the publisher's numbering from 24 is right (24, 25, 25A → 26, … 29 → 30). This is what B1 already does; now a regression test.
- **Proposed changes come first.** Wherever page numbers would change (added, renumbered, whited out), the program shows the proposed changes and waits for Steve's approval before writing anything.

**Review screen (2026-12-16)**

Toolbar button **Page Numbers** (`number.square`) shows the review beside the page:

- Pages grouped by song ("Song 3 · pages 40–52", "Not in a Song"), each with the printed number and where it is, how its number was decided, the proposed number, and an icon for the change: add, replace (white out and write new), move to the outer corner, remove a hand-written letter, or none. Filters: All Pages, Changes, To Check (unknown and guessed pages).
- Selecting a row selects the page, so the comparison and the inspector follow. The inspector's **Page Number** section edits it: type a number (the song's following pages are numbered on from it), Starts a song, Leave Unnumbered, Use Automatic. The same actions are on the list's context menu (several pages at once). Every edit is undoable.
- **Approve All N Changes…** ("Approve Page Numbers…" until 2026-12-27, "Approve Changes…" until 2026-12-18) saves a snapshot of the proposal in the project (`approvedPageNumbers`). The label shows Not approved / Approved (date) / Changed since approval: any later edit or re-reading that changes the proposal needs approving again. B2 will change only pages whose proposal matches the approval.
- **Accepting a guess (Steve, 2026-12-18).** A page marked "Guessed — please check" (or with no number found) stays marked until a person decides its number. Return in the Inspector's Number field now accepts the number shown even when it is unchanged, and the review list's context menu has **Accept Number(s)**: both record the page's current number (or none) as an edit, so it is no longer marked, and the song's following pages number on from it. Approving without accepting still applies the guesses as listed.
- Edits are saved per page (`PacketPageEntry.numbering`, a `PageNumberEdit`) and applied on top of the sequencer's plan by `PageNumberReview` (core, tested), so re-reading pages doesn't lose them. Numbers are read during the same background analysis as straightening, on the original page.
- Change rules (`PageNumberReview.change`): no number → none; nothing printed at the top (missing, cut off, or bottom only) → add; printed value differs → replace; right value not in the outer top corner (inner corner or center) → move; right value and place but a letter after it → remove letter.

**Stepping through a packet (Steve's request, 2026-12-16):** while reviewing (View > Review Changes, ⌘R, or the Review toolbar button; "Review Page Numbers" until 2026-12-18), a light, frosted panel sits in the middle of the corrected page with the song ("Song 3" until titles are added), the page number, how it was decided, and the change if any; it stays while a page loads, so stepping with the arrow keys doesn't flicker. The review list can be hidden (View > Show Review List, ⇧⌘R, or the Review List toolbar button) to step through pages with the sidebar and the panel alone. Whether the list is shown and its width (drag the divider) are remembered between runs and across windows (`ReviewSplitView`; `HSplitView` forgot the width). Song titles: Steve will add them later.

The panel sits over the middle of the page's top half (Steve, 2026-12-16), so it and the printed number at the top can be seen together.

**Leave a page as it is (Steve, 2026-12-16):** the inspector's Change row has a switch. Off: the page keeps its number (the song's following pages count on from it), but nothing is drawn, whited out or moved on it, e.g. when the printed number is there but wasn't found. The row then reads "Left as is (would add number)"; the list shows a raised-hand icon and the panel "Left as is". Also on the list's context menu (Leave Page As It Is / Allow Page Changes). Saved as `PageNumberEdit.leaveAsIs`; switching it changes the proposal, so it needs approving again.

Checked in the app on fa25 (178 pages): 14 songs, 34 pages to change; a typed number numbers the rest of its song on, Undo restores it, approval and "changed since approval" work.

**Showing the changes on the page (Steve, 2026-12-16; B2):** chosen from mockups of three real changes (add fa25 p. 106, replace "11A" with 13 on fa25 p. 119, move sp26 p. 4's "3" to the outer corner), each drawn as onion skin, highlight, and both, close up and at fit size.

- The "after" side shows the page as it will be written, with each changed area marked: a **dashed red box** where something is whited out, a **blue box** around the new number, and for a move a dashed **arrow** from the old place to the new. Boxes stay the same width on screen at any zoom, so they can be seen at fit size.
- Inside the boxes, an **onion skin**: the whited-out ink as a faint red ghost, the new number in blue. It's what shows exactly what changes when zoomed in; at fit size it is too faint on its own, which is why the boxes are there too.
- **Hold Space** to see the original in the changed areas; let go to return to the result. One key without a modifier, so stepping with the arrow keys and checking each page stays quick; holding rather than toggling, so the view can't be left in the wrong state. This is for overlapping old and new numbers (the "11A" → "13" replace), where the onion skin is jumbled. Space no longer scrolls the page; ignored while typing in a field.
- The indicators are for the screen only and never written to the exported PDF.

Found while making the mockups, for drawing in B2:

- A number cut off at the top edge (fa25 p. 106, reported as "add") leaves fragments that must be whited out too.
- New numbers must be placed relative to the page's own staves and edges, not at coordinates copied from another page: scans sit at different heights on the sheet, and copying p. 105's position put p. 106's number on the staff.
- The scans have no page that needs only a hand-written letter removed; "11A" is replaced because its page is renumbered.

**B2 built (2026-12-16), on branch `feature-b-page-numbers`, not merged:**

- `PageNumberLayout` (core) plans each changed page: what to white out (the old digits, a hand-written letter, fragments of a number cut off at the top edge) and where the new number goes. A replaced number in the outer corner without a letter takes the old one's place. Otherwise the number is placed like the song's own printed numbers, measured from the page's own staves: the median digit height, inset from the staves' end and rise above the first staff, mirrored for the other side. Font and weight come from comparing the song's printed numbers with Times and Helvetica, regular and bold, as thresholded shapes. The ink level matches the printed numbers.
- Safety rules: nothing is drawn where the scan has ink nearby (specks ignored), and nothing is drawn near an unread mark the size of a number (bar numbers just above the staff excepted). Such a page shows a problem in the review ("Number probably printed but not read", "Something is in the way", "Old number not found", "No room above the music") and is left as it is.
- `PageNumberRenderer` (platform) whites out with the paper color around the area, straightens, then draws the number upright at its mapped place. Export draws only the changes that are exactly as approved; it warns before exporting with changes unapproved or pages still being read.
- The app's "after" side shows the change as decided above (boxes, onion skin, hold Space). While reviewing page numbers it shows the proposed change; otherwise the approved one, which is what the export draws.
- CLI for testing: `score-prep straighten in.pdf -o out.pdf --page-numbers` applies the automatic plan without review; `--page-number-review DIR` writes before/after images of each page's top band.

**B2 results on all nine scans (automatic plan, no review):** 43 numbers drawn, 28 "probably printed", 51 "blocked". (Since 2026-12-17 the 28 "probably printed" are "printed, not read": no change, not a problem.) Nearly every blocked or probably-printed page really has its number printed, and B1 didn't read it, so most of B1's "add" proposals are wrong and the safety rules are what keep them off the page. The drawn ones checked look right: placement, weight, white-outs, and the cut-off remains on fa25 p. 106, sp26 pp. 11 and 65, fa23-2 pp. 28 and 29.

**After the crowded and cut-off changes (2026-12-17):** 55 drawn, 18 blocked. The 51 blocked pages had been sorted into: 22 printed but crowded (17 now "printed, not read"), 17 at the top edge (12 now redrawn: sp26 pp. 7, 11, 65, 67, 81, 83, fa26-1 pp. 4, 8, 10, 51, 53, 55; 3 whole, so printed: sp26 pp. 17, 63, 85; still blocked: fa26-1 p. 6, where almost all the 10 is above the edge and a whole one would touch bar number 46, and sp26 p. 69), 5 hand-writing where the number goes (sp25-1 pp. 17–25, still blocked, rightly), 7 other.

Fixed after Steve tried sp26 p. 4 (a move, shown as "Something is in the way"): the clear zone under a new number reached into the staff, and the top margin was at least the number's height, which pushed the 3 down onto the staff. Now the zone stops a quarter staff space above the staff, and the margin follows the song's printed numbers (half to one digit height). Totals are unchanged: sp26 p. 4 is now drawn, and sp26 p. 88 is now blocked by a dash near the top edge (probably the remains of its cut-off number), which is the safe outcome.

| Scan | Drawn | Probably printed | Blocked |
|---|---|---|---|
| fa25 | 27 | 2 | 4 |
| sp26 | 3 | 9 | 14 |
| sp25-2 | 0 | 7 | 3 |
| fa26-2 | 0 | 2 | 2 |
| pavane | 0 | 2 | 2 |
| sp25-1 | 11 | 4 | 9 |
| fa23-1 | 0 | 0 | 6 |
| fa23-2 | 2 | 0 | 1 |
| fa26-1 | 0 | 2 | 10 |

- [x] First requirements (above)
- [x] Examples from Steve (more welcome)
- [x] Analyze the examples
- [x] Gather requirements for finding numbers and songs (answers above)
- [x] B1: find existing numbers, songs and missing numbers; CLI report (`score-prep page-numbers`), on branch `feature-b-page-numbers`, not merged
- [x] Steve reviews the B1 results (below), especially the pages left as unknown or guessed (B1 judged good enough, 2026-12-17)
- [x] fa25 pp. 151–157 question answered (a new song at 24)
- [x] Review screen in the app (built before B2, since nothing may change before Steve approves; see "Review screen" below)
- [x] Steve tries the review screen on a real packet (2026-12-17)
- [x] Find out why the reader missed the printed "4" on sp25-2 p. 1 (Laudate Coeli Dominum title page: a clear "4" in the top-left corner, reported as "None found"). Start with `score-prep page-numbers --pages 1 --marks` and `SCOREPREP_READER_DEBUG`, to see whether `MarginMarks` missed the mark or Vision misread it.
- [x] Mock up how changes are shown on the page (onion skin, highlight, both); Steve chose both, plus hold Space for the original
- [x] B2: draw the numbers and white out the old ones; only after the proposed changes are shown (as above) and approved
- [x] Redraw page numbers cut off at the top edge (Steve, 2026-12-17; done 2026-12-17). A number to add whose remains touch the top edge is drawn again in line with them, just below the edge (the song's usual place, lower, ran into bar numbers and brackets), with the remains whited out; only the new number's own box must be clear. A 4 px ink grid can't tell a whole number at the edge from a cut one, so `findCrowded` also offers marks touching the top edge, and one counts as the printed number only if Vision reads it as exactly the number and it is at least 80% of a digit's height (Vision reads cut numbers with 65–79% showing, fa26-1 pp. 10, 51; whole ones measured 84–111%).
- [x] Steve tries B2 in the app: the marks on the "after" side, hold Space, approve, export (2026-12-17: "looking great")
- [x] Read more of the printed numbers B1 misses: decided not to (2026-12-17). In a sample of 20 of the 77 inferred pages, 19 had a number printed: 10 clear but unread by Vision, 7 cut off by the scanner (redrawing them is right), 2 tangled with handwriting. Every inferred number matched the printed one, so better reading wouldn't change any number, only the review's noise. Instead, an "add" next to an unread number-sized mark is now "printed, not read" (`PageNumberLayoutResult.printedUnread`): no change and no warning, instead of the "probably printed" problem. On all nine scans, the 28 "probably printed" proposals became that; drawn (43) and blocked (51) are unchanged. A replace, move or letter removal next to such a mark is still a problem. Then the 51 "blocked" pages were sorted (2026-12-17): 22 had the number printed and readable but crowded (next to hand-writing, a rehearsal box or a bar number), so `MarginMarks` didn't offer it; 17 had it at the top edge, often cut off; 5 have hand-writing where the number goes; 7 other. For the 22: `MarginMarks.findCrowded` offers runs of 1–3 similar-height pieces in the outer top corners, read in a separate Vision request (`PDFPageNumberScan.crowded`), and the layout takes one as the printed number only if it reads as exactly the number to add, near where it goes, isn't a bar number and isn't part of a longer number (the "18" of bar 184 on sp25-1 p. 31 matched before that rule). B1's own results are unchanged. 17 of the 22 are now "printed, not read"; drawn pages are exactly as before.
- [x] A printed page number on the original must not be cut off on the straightened page (Steve, 2026-12-16; done 2026-12-17): examples sp26 pp. 17, 19, 21, 27. Cause: the rotation about the page center lifts one top corner (by 10–17 px at ~1° on these pages), and their numbers sit within ~17 px of the top edge. Fix: after straightening, the result is moved by whole pixels (`Correction.offsetX/Y`, chosen by `Straightener.inkOffset`) so the least ink near the edges is pushed off the page; whole pixels keep staff lines on whole rows. Shapes that don't count: specks (< 30 px of ink), long thin lines (> 1/10 of the page long, < 1/50 thick), and slivers along an edge within 1% of it (the paper's edge, often tilted or dashed); a move must save at least 8 cells of 2 × 2 px. Without those rules the paper's edge moved a third of all pages by up to 44 px for nothing. On all 733 pages, 44 pages move (most by 2–15 px, mostly sp26 pages with numbers near the top); the 4 examples move 4–11 px down and keep their whole numbers. The validation results are unchanged (same 7 faint pages miss the target; the moved pages differ by JPEG noise only, at most 0.04°). B2's drawing follows the move, since it maps points through the corrections.
- [x] B3: songs and numbers in the app, easy to edit (the review screen)
- [x] Gather remaining requirements (style of the added numbers)
- [x] Design
- [x] Code review, then merge into `main` (2026-12-17)
- Manual edits on the page moved to Feature I (2026-12-17).
- [x] Hold ← or → to see one side of a change (Steve, 2026-12-17; done 2026-12-17, Steve tried it in the app: "It works"). On the "after" side only, like Space: hold ← for only what is removed (the area whited out, the removed ink in full red, the dashed red boxes; no new number, no blue), hold → for only what is added (the area whited out, the new number in blue, the blue box and arrow; no red). For a number replaced in place, where the onion skin's red and blue overlap. Both are drawn against the page whited out but without the new number (`PageNumberRenderer.renderStages`), so ink where old and new strokes cross shows in each. Same rules as Space (`HoldKeys`): only on a page with a change, held not toggled, left alone in a text field or on a focused control; on such a page ← and → no longer scroll a zoomed page sideways.

**Clearer approval (Steve, 2026-12-27).** Accept Number (which number a page gets) was easily taken for approval (what is exported), and the icons looked the same before and after approving.

- [x] A change's icon is outlined until it is approved exactly as proposed, then solid, in the list and the page's panel. A page edited after approval goes back to outlined by itself.
- [x] The button says how many changes it approves: "Approve All 7 Changes…". Edge marks aren't counted, as they need no approval.
- [ ] Steve tries it in the app

### Feature C — Printing and tablet versions (**done**, merged into `main` 2026-12-27)

Make two versions from the same processed pages. Singers with printed music put tabs between songs, so in print every song starts on a new sheet, with its odd pages on the right.

**Requirements (Steve, 2026-12-27)**

- **For Tablets:** the pages as they are exported today; nothing is added.
- **For Printing:** pages are added before a song, depending on where the previous song ends and the new one starts:

  | Previous song ends | New song starts | Add |
  |---|---|---|
  | even | odd | nothing |
  | even | even | cover page |
  | odd | odd | blank page |
  | odd | even | blank page, then cover page |

- **Cover page:** the song's title, on the otherwise blank odd page before a song that starts on an even page. One fixed position and size; no composer. Blank pages are empty.
- **Front matter:** a program page (without music) directly before a song that starts even takes the place of its cover. Without one, a first song that starts even gets a cover.
- **Scanned title pages** without a number count as the number before the next page: a title page followed by p. 3 is p. 2, so the song starts even and gets a cover; followed by p. 2 it is p. 1, so the song starts odd. (In `TestData/`, as found automatically: 10 songs start even this way, e.g. fa25 p. 31, and 20 start odd.) Nothing is ever added between a title page and the music.
- **Export:** always writes both versions in one step.
- **Never a blank in the middle of a song.** If a song's pages are reordered and renumbered, odd numbers still go on the right, even where that differs from the original printing. So the numbers after review (Feature B) decide, not the printed ones.
- **Unapproved page numbers:** For Printing is allowed, with a warning.
- Typing titles onto the music itself is not part of this; see Feature K.

**Sample:** `SMC Fall 2026 for printing.pdf` (160 pages) and `SMC Fall 2026 for tablets.pdf` (148 pages), prepared by hand by Steve. All 12 added pages (6 blanks, 6 covers) follow the table; the program on p. 1 stands in for the first cover.

**Design**

- A pure planner in `ScorePrepCore` takes the reviewed pages (song, number, title page) and returns the output pages: packet page, blank, or cover with a title. It counts output pages to know which side comes next, so a gap in one song's numbering can't put the following songs on the wrong side; it warns about such songs.
- Song titles: editable per song and saved in the project (songs are only "Song 3" today). Suggest one read from the first page, if reading it proves reliable; some songs have no title there.
- The app shows the added pages before exporting.
- One export, one file name to choose; it writes "NAME for printing.pdf" and "NAME for tablets.pdf", the way Steve names them, and asks before replacing either. Each scan page is processed only once and used in both files.
- Added pages take the size of the song's first page.

- [x] Gather requirements
- [x] Design
- [x] Core: the planner (`PrintLayout`), with tests. It gives the same 160 pages as Steve's Fall 2026 file, with all 12 added pages in the same places
- [x] Platform: write both PDFs from one run, with blank and cover pages (`PacketOutput`, `CoverPage`)
- [x] App: song titles, the added pages, exporting both, warnings (builds; not yet tried by hand)
- [x] Steve tries it in the app (2026-12-27: "works great")
- [x] Code review (2026-12-27). Fixed: music in no song (fa23-2 pp. 18–21, "Lo, How a Rose", with only handwritten numbers) was taken for a program page, so the next song got no cover, and nothing warned about it; a title still being typed could be left out of an export or lost on selecting another song; exporting while numbers were being read started the reading over; `--print-layout` was ignored with `--json`. Left: removing a song's first page also removes its typed title
- [x] Merge into `main` (2026-12-27)

**As built (2026-12-27)**

- Added pages are listed in the review list, before their song. They are not in the sidebar, whose rows are the packet's pages and can be dragged.
- Covers: Helvetica Bold 32 pt, centered, starting 20% down the page (Steve's own were about 30–36 pt, at different heights). Long titles wrap.
- Titles read from the first page (`SongTitleReader`, `SongTitle`): the largest clear line in the top 14% of the page, with capitals changed to title case. Mostly right on `TestData/`, but handwriting and lines such as "Sing Along" can win, so a title that isn't confirmed is named in a warning before exporting.
- A song's title is saved on its first page (`PacketPageEntry.songTitle`).
- Exporting waits until all page numbers have been read, because the printing version depends on them.
- A page score-prep can't analyze (e.g. one with typed text on it) counts as being in no song, so it splits its song; "Continue the Previous Song" joins it again.

### Feature D — Before/after image diff preview (**Done**, milestone M4)

M3 already has a first version: swipe comparison with linked zoom and pan, a staff-line overlay, and a page sidebar with status badges.

In the app, compare a page before and after processing, modeled on the image diff added to GitUp in [PR #748](https://github.com/git-up/GitUp/pull/748). That PR adds a **swipe** comparison: the two images are overlaid and a draggable divider shows the original on one side and the result on the other. Images load in the background, with a spinner, so the UI never stalls.

Initial idea for score-prep:

- A page-thumbnail sidebar with a status badge per page (straightened, fallback, skipped).
- A main view in **swipe** mode, with a draggable vertical divider. Zoom and pan stay linked between the two sides.
- An optional overlay of the detected staff lines.
- Possible later modes: side-by-side, onion skin (opacity slider), difference.

**M4 requirements (Steve, 2026-12-14):** a **side-by-side** mode, to step quickly through a whole packet and check every page before it goes to the printer. The up and down arrow keys move between pages, as in swipe mode.

**Design:** a Swipe | Side by Side picker in the toolbar and in the View menu (⌘1, ⌘2), remembered as an app preference. Side by side shows the original on the left and the page as it will be exported on the right, each fitted to its half, with its own label and the staff-line overlay. Zoom is shared; the two scroll views are kept in step in AppKit (`ScrollSync`, on the clip views' bounds changes, allowing for the leading inset of the pane under the floating sidebar). The arrow keys keep working because the page list keeps keyboard focus.

- [x] Gather requirements (side by side first)
- [x] Side-by-side mode with linked zoom and pan, mode picker and View menu commands
- [x] The "after" label says what happened, in both modes: Straightened; Rotated (Rotate only mode); Unchanged (no music); Not Straightened (straightening off). A page with music that couldn't be straightened gets a **red** label: "Unable to Straighten", or "Unable to Straighten (Rotated)" when Automatic fell back to rotation. "Has music" = staves were detected (text pages report "no staves/staff lines found").
- [x] Go to Page… (⌘G, View menu, or click "Page X of Y" in the inspector) selects a packet page; clicking the inspector's "Scan page" row, or Go to Scan Page… (⌥⌘G, the Option alternate of Go to Page in the View menu), goes to a page of the selected page's scan. The page list scrolls to the selection.
- [x] Steve tries it on a real packet (2026-12-14)
- [x] Side by side: scroll bars drawn over the page (Steve, 2026-12-17; fixed 2026-12-17). The panes are kept a point away from the sidebar, inspector and toolbar, so each pane's scroll view is exactly the pane (see the decisions log).
- [ ] Swipe mode: the scroll bar is invisible (Steve, 2026-12-17; not started, don't start until Steve says). The swipe view's scroll view runs under the inspector (the page shows through the translucent inspector), so its vertical scroll bar is drawn under the inspector where it can't be seen. Same cause as the side-by-side fix above, but swipe extends under the floating sidebar on purpose, so the fix has to keep that.
- Later, only if Steve asks: onion skin and difference modes (not part of M4)

### Feature E — Remove copy edges and scanner shadows (**done**, merged into `main` 2026-12-21)

Remove copy edges and scanner shadows along the page edges: thin lines and gray or dark bands left by the edge of the sheet that was copied or scanned, without removing wanted annotations.

Requirements (Steve, 2026-12-17):

- Automate only the easy cases; anything missed is fixed by hand in Feature J. **Avoiding false positives matters most.**
- Out of scope: specks and punch-hole ghosts (they don't affect legibility), gray or yellowed backgrounds, bleed-through.
- Automatic, with an on/off switch for each page (like the straightening mode); no approval step.
- What is removed is shown with the page-number hold keys: ← shows it with the other removals, Space shows the page as it was. The keys must then also work on pages with only a removal.

Survey of all 733 pages (2026-12-17): punch holes show only on fa23-2 pp. 1 and 3 (thin faint arcs at the left edge, the hole's upper rim), so they are left to Feature J. Edge lines and shadows are common, e.g. fa25 (short lines along the bottom edge, pp. 1–30 and 82–100; slanted edge lines, pp. 108–178), sp25-1 pp. 1–15 (dark line near the right edge, heavy on p. 15) and p. 42 (black block, bottom right), sp25-2 pp. 1–21 (slanted lines), sp26 p. 26 (dark shadow, bottom left), fa26-1 p. 6 (dark smudge, bottom right) and pp. 33–38 (frame lines of a copied page).

**Design (built 2026-12-18).** `EdgeArtifacts` (core) finds them on the original page, using its staff analysis; the page is whited out before straightening, as B2 does with old numbers, so the result is straightened once. Three kinds, all outside the **music block** (the staves' extent, plus 3 staff spaces beside it for brackets and braces and 8 above and below for lyrics, dynamics, low ledger notes and pedal marks):

- **Lines** (ink): thin (≤ 0.12 in), straight, within 6° of the nearest edge's direction and within 1 in of it, at least 1 in long in all; dashes in a row count as one line if at least half its span is ink. Each piece must be even (no hook or tick: a pedal mark's ends), straight (no slur), and the line must be clear: no other ink in a corridor 0.08 in either side (a row of lyric hyphens), none within 0.3 in past either end in line with it ("Ped." and its dashes), and none between it and the edge (a footer rule has text below it).
- **Bands**: the same rules on the shadow mask (anything 40 levels darker than the paper), up to 0.35 in thick: dark streaks near an edge that don't touch it (sp25-1 p. 15).
- **Shadows**: shadow-mask shapes touching the page's edge along at least 0.5 in and reaching no more than 1 in into the page, with nothing letter-sized inside (neither a separate ink shape nor a shape clearly darker than the shadow itself).

Finds that overlap on the same side are joined into one. Lines are filled with the paper next to them; bands and shadows with the page's paper. The pixels whited out are the shape itself, widened by about 0.01 in and by its lighter fringe.

**Where it shows.** Export: each page's switch (`PacketPageEntry.removeEdges`, on by default, also for older projects) is passed as `PacketPage.removeEdges`; the page report counts them (`edgesRemoved`). App: Inspector ▸ Edges ("Remove edge marks", and how many were found), also in the page list's context menu and for several selected pages. While reviewing page numbers, what is removed is marked like an old number (dashed red box, red onion skin) and the hold keys work on any page with something marked: Space shows the page as it was, ← only what is removed. Outside the review, edge marks are removed but not marked. The review list's Changes filter also lists pages with edge marks to remove ("N edge marks" in the row, and a count in the summary); the counts come from the background analysis (`PageState.edgeMarks`), so they don't wait for a preview. On pages whose switch is on, the page-number layout leaves them out of the ink a new number must avoid, so an edge line no longer blocks a number; with the switch off they still block it, since they stay on the page (the scan keeps both ink grids, `topInk` and `topInkWithoutEdges`, and `layoutInputs` picks one by the switch; the marks are found with the image's dpi, as on export). CLI: `score-prep edges in.pdf … [--overlays DIR] [--explain]` lists what would be removed (overlays: red pixels, orange boxes for lines, magenta for shadows, blue music block; `--explain` says why each long piece near an edge was left alone); `straighten --edges` removes them.

**Results (2026-12-18).** On all 733 pages: 223 pages have something removed (fa23-1 1, fa23-2 21, fa25 65, fa26-2 36, sp26 26, sp25-1 16, sp25-2 41, fa26-1 17, Pavane 0). Every find was checked by eye on overlays; the false positives seen while tuning (pedal brackets under the music, a dashed "Ped." line, a system bracket) are now left alone, with tests for each. About 0.12 s per page; a full export with `--edges` takes as long as before (≈ 23 s for all 733 pages), and the straightening results are identical (same median, worst and 7 misses). Left for Feature J: corner wedges (fa26-1 p. 6), a shadow joined to the music (sp26 p. 26), light gray gradients (sp25-1 p. 42), and the punch-hole arcs.

**Steve's misses (2026-12-18).** Copy edges that were found only in part (sp25-1 pp. 2 and 10, sp26 p. 70) or not at all (sp26 p. 6) because the scanned line jogs sideways a little where the copy shifted, wanders in slope, or is broken into ragged bits too short to be dashes; those bits counted as "other ink along it". Now: pieces join when one carries on where the other leaves off (in line where they meet, within 0.04 in sideways; 1.5°, or 3° for pieces that touch); the corridor follows the pieces (`Track`); thin bits centered on the line, inside the corridor or just past its ends, are part of it (`liesAlong`), but a stroke beside the line is not. If a joined line fails as a whole (too sparse, other ink past its end), its parts are judged as before, so no earlier find is lost. Result: 226 pages (3 more), no find lost, 38 pages changed, all checked on overlays (mostly lines now found at full length). Still missed, left for Feature J: sp25-1 p. 4's faint dotted line on the right (too faint to be ink), sp25-1 p. 18's line beside the system brackets (inside the music block), and the faintest ends of some lines.

**Corners and frames (Steve, 2026-12-18: fa26-1 p. 38).** Lines along two edges that meet are one piece of ink whose box covers the music, so it was rejected as "in the music" without being looked at. Now a piece at least 1 in each way whose box overlaps the music block but none of whose pixels are in it is split into its horizontal and vertical arms (by each pixel's longer run), and each arm is judged as a line on its own (`Components.splitFrames`). Found: fa26-1 p. 38 top and left, and p. 34's frame (top and left; its right and bottom sides are still left). No other page changed; 227 pages in all.

**Pages without staves are left alone (Steve, 2026-12-18, after code review).** With no staves there is no music block to keep clear of, so a rule or gray box near an edge could be taken for a copy edge, and pages without staves must stay byte-identical. `EdgeArtifacts.find` now finds nothing on them. Two pages lose real copy edges, left for Feature J: fa25 p. 135 (pronunciation guide, line down the left edge and a short one at the bottom) and sp25-1 p. 1 (repertoire list, short line at the bottom right). 225 pages in all; no other page changed.

- [x] Gather requirements
- [x] Design
- [x] Build the detector (`EdgeArtifacts`, tests in `EdgeArtifactsTests`) and `score-prep edges`
- [x] Export (`PacketPage.removeEdges`, `straighten --edges`), with a PDF test
- [x] App: per-page switch, inspector, marks and hold keys while reviewing page numbers
- [x] Steve tries it in the app (2026-12-18: the switch, marks, undo and hold keys work)
- [x] Changes filter lists pages with edge marks to remove (Steve, 2026-12-18)
- [x] Code-review fixes (2026-12-18): pages without staves keep their edge marks; a new page number avoids edge marks on pages whose switch is off; `score-prep edges` reports pages it couldn't read and overlays it couldn't save

### Feature F — Re-create text-only pages as PDF text (**Preliminary**)

Pages that contain only text, such as a concert program page (Fall file, page 1), are replaced with real PDF text instead of a scanned image. The result is sharp at any zoom, searchable, and smaller.

*Details to come from Steve.* Open questions:

- How should text-only pages be detected: automatically (no staves found, mostly text according to Vision), or marked by hand in the app?
- How closely must the layout and fonts follow the original: faithful reproduction, or a clean re-typeset in a house style?
- What happens to handwriting on such pages (e.g. Pavane page 10): keep it as an image, leave the page as a scan, or something else?
- Should an editable text step come between OCR and output, so mistakes can be fixed?

Candidate pages in the test data (the 8 pages straightening leaves unchanged): Fall 2026 part 1 p. 1, Fall 2025 p. 135, Spring 2026 pp. 1, 96, 97, 98, spring 25 part 1 p. 1, Pavane p. 10.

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

### Feature H — White out crossed-off stanzas (**Dropped** 2026-12-27)

Where a stanza of the lyrics has been crossed off by hand on the scan, white it out. Not needed as a feature of its own: the erase tools (Feature J) cover it (Steve).

### Feature I — Place page numbers by hand (**done**, merged into `main` 2026-12-23)

A page that needs a number added, but where the program can't add one (something is in the way, or there is no room), gets its number by hand. Split out of Feature B (Steve, 2026-12-17); erasing by hand is now Feature J.

**Requirements (Steve, 2026-12-23):**

- The app puts the number at a best-guess place and Steve drags it.
- Overlap with handwriting or music is allowed: Steve judges by eye.
- The number always matches the song's font and size. Resizing only if it turns out to be needed.
- Only placing numbers, no erasing.
- Numbers placed by hand are shown in green (blue and red are taken).

**How it works:**

- In Review, a blocked page shows the number in green in a dashed box, where the layout would have put it. Dragging it, or Keep Here in the inspector, places it (solid box). A guess that hasn't been placed is never exported, even after approving: 7 of the 17 blocked pages have their number printed but not read, and would get a second one.
- A placed number is approved and exported like any other change. Undo Placement (inspector) goes back to the program's decision; every step can be undone.
- The place is saved in `PageNumberEdit.placement`, in the scan page's own pixels, so it stays with the music if the straightening changes. If the page no longer needs a new number, it is ignored.
- `PageNumberDrawing.manual` marks such a drawing: nothing is whited out for it but an old number it replaces, and the page isn't moved to keep it on the paper, so the page stays still while it is dragged. (A number the program could add by itself is an exception, see "Moving an automatically added number" below.)
- The number floats over the preview (`ManualNumberView`) rather than being drawn into it, so moving it doesn't make a new preview. Space and ← hide it.

**Blocked pages in the samples (2026-12-23, edge marks removed):** 17 to add. No number visible: sp25-1 pp. 17, 19, 22, 23, 25 (handwriting), 29. Cut off at the top edge: fa26-1 p. 6, sp26 pp. 69, 72, 88. Printed but not read: Pavane pp. 8, 9, sp25-1 pp. 5, 71, sp25-2 pp. 2, 4, 94. (sp26 pp. 72 and 73 are scanned in the wrong order, so 67 is proposed for p. 72, which is printed 68.) A blocked move (sp26 p. 5) can be placed by hand since 2026-12-28.

- [x] Gather requirements
- [x] Design
- [x] Core, renderer and app, with tests; overlay and export compared on sp25-1 pp. 17, 22, 29 and sp26 p. 69
- [x] Steve tries it in the app: manual placement works (2026-12-23)
- [x] Code review, then merge into `main` (2026-12-23)

**Add Number Anyway (2026-12-27)**

On a page marked "Printed, not read" (`printedUnread`), the program takes a number-sized mark for the page's own number and adds nothing. fa26-2 p. 23 shows why that must be possible to overrule: its printed 4 is mostly cut off, and typing 4 in the Number field changes nothing.

- [x] An "Add Number Anyway" button in the inspector for such pages. It puts the number on the page in green, to drag as usual, in the song's font and size. What is left of the old number is erased by hand (Feature J). `PageNumberLayoutResult.anyway` is where it starts; taking it saves an ordinary placement, so "Undo Placement" and approval work as for other numbers placed by hand
- [x] Steve tries it in the app (2026-12-27: "This works")
- The green number isn't offered on these pages by itself: 19 of the 20 checked had their number printed.

**Moving an automatically added number (2026-12-27)**

- [x] In Review, a number the program adds by itself (blue) can be dragged. While dragged and afterwards it is green, a number placed by hand like any other: "Undo Placement" puts it back, and it must be approved (again).
- If the program also removes a cut-off number's remains, they stay removed (`cutOffArea` is kept in the moved drawing). For numbers it can't add by itself, nothing is removed, as before.
- The page doesn't shift when the number is moved: `automaticPlace` keeps the program's own place, and the page is moved to keep that on the paper, as before. (Found in the code review: 9 of 14 pages in sp26 and fa26-1 shifted by 2–19 px.)
- The page stays on screen while its preview is remade, with the number shown in its new place at once, so the zoom and place are kept.
- [x] Steve tries it in the app (2026-12-27: "It works")
- [x] Code review of both additions, then merge into `main` (2026-12-28)

**Placing numbers that are moved or replaced (2026-12-28)**

sp26 p. 5 has its 4 printed at the top right, but something is in the way at the top left, and a blocked move couldn't be placed by hand.

- [x] A blocked move or replacement offers the number in green to drag into place, as a blocked add does. The old number stays until the new one is placed, and is then whited out
- [x] Numbers the program moves or replaces by itself can be dragged too
- [x] Steve tries it in the app (2026-12-28: "It works")
- [x] Merged into `main` (2026-12-28), without a code review (Steve)
- If the old number was read but its ink can't be found, nothing is offered: it would leave two numbers on the page.

### Feature J — Erase by hand (**done**, merged into `main` 2026-12-27)

White out an area of a page by hand where the automatic features fall short. Split out of Feature I (Steve, 2026-12-23). First uses: the remains of cut-off page numbers beside one placed by hand (sp26 p. 69), copy edges and shadows Feature E misses, and unwanted lines of lyrics.

**Requirements (Steve, 2026-12-25):**

- A paintbrush of variable size first, then a tool that erases the whole mark it touches.
- Erasing is a separate mode, so a stray drag can't erase anything.
- Not needed over a staff (staff lines are never redrawn), but between staves, e.g. an unwanted line of lyrics.

Not planned: Béziers (slow to use, and the area around a mark is usually blank). Polygons only if large areas prove tedious with a big brush.

**J1, the brush:**

- Erase mode: toolbar button, View ▸ Erase by Hand (⌘B); Esc or Done leaves it. The "Original" and "Straightened" labels are hidden meanwhile (Steve). Dragging on the "after" side erases; Shift-drag draws a straight line, and Shift-click a straight line from where the last stroke ended. `[` and `]` or the slider change the brush's size. While the slider is dragged, the brush is shown at its real size in the middle of the corrected page. Each stroke is one undo step; Restore Page brings back everything erased on the page.
- Clicking a stroke selects it (highlighted; the one a click would select shows faintly under the pointer), and Delete deletes it. Clicking again at the same place selects the next stroke below, then starts again from the top (Steve). With a stroke selected, a click elsewhere only deselects; a click on a stroke never erases, but a drag starting there does. In erase mode Delete never removes pages from the packet, even when the page list has focus.
- Strokes can also be selected and deleted in Review (Steve, 2026-12-26), where the selected one's dashed box becomes solid and the page otherwise works as usual: only the erased areas take clicks, and a page number placed by hand stays on top so it can be dragged. Once a stroke has been selected, Delete doesn't remove pages until another page is selected.
- Strokes (`EraserStroke`) are saved in `PacketPageEntry.erasures` in the scan page's own pixels, so they stay on what they erased if the straightening changes.
- Everything under the brush is filled, not just dark pixels, which would leave a pale ghost. The color is the paper's around the stroke, or the page's if the surroundings are shadow or ink (`Eraser`, core).
- Erased on the original before straightening, after edge marks and old numbers; new page numbers are drawn on top. Erasures don't count in the page's move (`inkOffset`), so the page never moves under the eraser.
- New strokes are drawn over the preview in the paper's color until the new preview is ready; the old preview stays up meanwhile, so the view keeps its place.
- In Review (when not erasing) what was erased is marked like an edge mark, with the hold keys.
- Known limits: the page-number layout doesn't know about erasures (erasing what blocks a number doesn't unblock it), and the review list's Changes filter doesn't list pages that only have erasures.

**J2, whole marks:**

- Erase mode's bar has a Brush / Mark switch; B and M choose them too, except while typing in a text field (Steve, 2026-12-26). With Mark, pressing on a mark highlights everything connected to it, dragging on adds every other mark touched, and releasing erases them all as one erasure; Esc cancels (Steve, 2026-12-26). AppKit drops key presses while the mouse is down, before event monitors see them, so `WindowKey` watches the Esc key's state during a sweep. A drag can start on blank paper. Clicking an erased area selects it, as with the brush.
- Ink that is left beats what was erased (Steve, 2026-12-26: a dot or comma beside an erased line was hard to click): with either tool, a click selects an erased area only if there is no ink under the brush, or within 3 points of the pointer with Mark. Staves don't count.
- Around an erased mark, faint JPEG noise (up to 8 px away, at most 30 levels darker than the paper) is cleaned when it is filled, except within 2 px of other ink (`Eraser.cleanNoise`); it showed as traces of the erased line (fa26-2 p. 29).
- Not done: picking up small marks nearby by itself, as it would take commas and dots that belong to the line above.
- `MarkPicker` (core) works on the original page with edge marks and the old page number already gone. It takes the ink connected to the point, with its soft edge; if there is no ink there, a fainter level is tried. It never enters a staff (also where the staff goes on past the traced part), so pressing on a staff does nothing. Outside the staves music isn't told from other ink (stems, slurs, barlines between staves): the highlight shows what would go.
- What is already erased is no longer there, so a mark can be cut from its neighbor with the brush first.
- Saved as an `EraserStroke` with `runs` (the pixels, as compact text) instead of points, so a later change to the picker doesn't change what was erased.
- Tried on real pages: fa26-1 p. 6 (corner wedge, pencil marks), sp26 p. 26 (shadow at the left), fa25 p. 135 (copy edge). Broken lines take a press per piece, and a shadow's pale outer part stays; the brush does the rest.

- [x] Gather requirements
- [x] Design
- [x] J1: brush in core, renderer, export and app, with tests
- [x] Steve tries the brush in the app (2026-12-26: working well)
- [x] J2: erase the whole mark touched, highlighted before the mouse is released, stopping at the staves (built 2026-12-26, with tests)
- [x] Steve tries erasing whole marks in the app (2026-12-26: dragging across marks and Esc work)
- [x] Code review (2026-12-27). Fixed: in swipe mode a drag past the divider erased under the original, and zooming during a drag could leave it unfinished; Esc held past the end of a canceled sweep left erase mode; erasures were applied to a new scan of the page (now held back, with a banner and an export warning). Measured and left alone: cleaning noise beside staves (2,386 marks on 74 real pages: 4 pixel columns of one page's staff lines changed). Left as is: memory for cached previews with very large erasures in Review.
- [x] Merge into `main` (2026-12-27)

### Feature K — Text tool (**Preliminary**)

Type text onto a page by hand, for example a title at the top of a first page that has none ("Bach Magnificat" and "Joy to the World (sing-along)" in Steve's Fall 2026 files). Placed by hand, never automatic. Appears in both the printing and tablet versions. Split out of Feature C (Steve, 2026-12-27).

- [ ] Gather requirements
- [ ] Design

---

## 5. The app (scope grows with the features)

### Design (M3, agreed 2026-12-14)

**Who and where:** Steve, on his own Mac. Target the current macOS (27) and Xcode, so the app can use the new SwiftUI `Document` API and the current system look. No sandbox, signed to run locally. See "Distributing to others" below for what changes if other volunteers need it.

**Document = a packet project.** A project collects one or more scanned PDFs into one **packet** (e.g. "Fall 2023 part 1" + "part 2"). Page numbers (B) and folder blanks (C) apply to the whole packet. The project is saved as a small package, `Name.scoreprep`, containing `project.json`:

- **Sources:** each scanned PDF, as a file bookmark plus its last known path, size and page count. Scans are never copied or modified; if one moves, the bookmark finds it, and if it's gone the app asks for it.
- **Pages:** the packet's page order, each entry pointing at (source, page number), with per-page settings. M3 has one: straightening = automatic / rotate only / off. Later features add theirs here (piece starts for C, page-number overrides for B, text edits for F/G).
- **Settings:** JPEG quality (default 50).

Processing results are **not** saved. Straightening is deterministic and fast (~12 s for 178 pages on 8 cores), so the app re-analyses pages when a project opens and re-runs the pipeline on export. This keeps project files small. A disk cache can be added if this becomes slow.

**Window layout** (one window per project):

```
┌────────────┬───────────────────────────────────────┬──────────────┐
│ Pages      │  Before │ After   (swipe divider)     │ Inspector    │
│ ▸ Part 1   │                                       │ Source, page │
│   [thumb] 1│      page preview, zoom + pan         │ Image: dpi…  │
│   [thumb] 2│      linked on both sides             │ Straightening│
│ ▸ Part 2   │                                       │  mode picker │
│   [thumb] 3│      optional staff-line overlay      │  tilt, warp, │
│   …        │                                       │  after angle │
└────────────┴───────────────────────────────────────┴──────────────┘
 toolbar: Add Scans…  ·  progress  ·  Overlay  ·  Export PDF…
```

- **Sidebar:** packet pages in order, grouped by source file, with thumbnails, packet page numbers and a status badge (waiting, straightened, rotated only, unchanged, unsupported, failed). Multiple selection; remove pages from the packet; reorder source files.
- **Detail:** the selected page as a swipe comparison (Feature D, first version): original on the left of a draggable divider, straightened on the right, with zoom and pan shared by both sides. A toggle draws the detected staff lines.
- **Inspector:** source file and page, image details (size, dpi, JPEG/1-bit), the straightening report (tilt, warp, staves, measured angle and bend after), and the per-page straightening mode.
- **Processing** starts automatically when scans are added or a project opens; progress shows in the toolbar and can be canceled. Changing a page's mode re-processes just that page.
- **Export PDF…** writes the whole packet as two PDFs, for printing and for tablets (Feature C), using the M2 pipeline.

**Code layout:** `App/ScorePrep.xcodeproj` with the app in `App/ScorePrep/`, using the package's `ScorePrepCore` and `ScorePrepPlatform` libraries. The PDF writer is generalized so a packet can draw pages from several source PDFs.

### Tasks

- [x] Xcode project and app target using the package libraries (macOS 27, Swift 6)
- [x] Project document (`.scoreprep` package, `project.json`), with undo for every change (needed for autosave)
- [x] Add scans to a packet (file picker and drag and drop); missing or moved scans are found via bookmarks or re-located
- [x] Sidebar page list: thumbnails, grouping by source, status badges, remove pages, reorder sources (context menu on a scan's header)
- [x] Drag pages in the sidebar to reorder them, also into another scan's run (added 2026-12-16 for pages scanned out of order, e.g. sp26 pp. 72–73). The sidebar is a flat list: scan headers are rows of their own that can't be dragged or selected.
- [x] Background processing with progress and cancel; per-page re-processing when its mode changes
- [x] Swipe comparison with linked zoom and pan, and a staff-line overlay (Feature D, first version)
- [x] Inspector with page details, report and per-page straightening mode
- [x] Export the packet as one PDF (`PDFStraightener.runPacket`: pages from several scans, per-page mode)
- [x] Steve tries the app on real packets; fix what he finds (done 2026-12-14: working well)
- [x] JPEG quality setting: inspector Export section, saved per project (default 50), undoable; the preview re-encodes at it and shows the page's size before → after
- First fixes from Steve's use: Core built with -O in Debug (was ~4 s/page), comparison split measured from the image frame (the scroll view extends under the floating sidebar), corner labels, no stale preview while loading
- [x] View menu: Zoom In, Zoom Out and Zoom to Fit Page (⌘+, ⌘−, ⌘0). `ViewCommands` reaches the front window through focused-scene bindings; the shortcuts moved from the toolbar buttons to the menu items
- [x] View menu: "Show Staff Lines" toggle (⌘L; no clash in the app)
- [x] File ▸ Export PDF… (⌘E; Steve, 2026-12-23): `ExportCommands`, the same action as the toolbar button; the shortcut moved from the button to the menu item
- [ ] Later: settings per feature; export folder and tablet versions (Feature C)
- [x] Remember the window's position and size between runs (Steve, 2026-12-16; done 2026-12-17): `WindowPlacement` saves the frame and whether the window is in full screen (`ProjectWindowPlacement` in user defaults) and restores them with `setFrame`. Only one window holds the place at a time; the untitled window that a project replaces hands it over. At first this used AppKit's frame autosave, but it ignored a saved frame of a zoomed window, or of one on the Sidecar display above the main one, opening the window at its default place on the main display (Steve, fixed 2026-12-17). `setFrame` works on every display and keeps a zoomed window zoomed. Checked with real windows on the three displays (left, left zoomed, Sidecar, full screen, closed while in full screen); leaving full screen can't be driven from the shell, so Steve checks that.
- [x] A project with scans opened but no other changes quit without asking to save (Steve, 2026-12-16; fixed 2026-12-17). Adding scans runs in the Open panel's or a drop's callback, outside any event; registering undo there opened an automatic undo group that stays open until the next event, and AppKit doesn't count the change until it closes. `ProjectDocument.change` now closes a group of its own when called outside an event. Tested by adding a scan with no further events: the document is edited at once, and Quit shows the Save panel. **Changed the same day (Steve):** opening scans in a new project is only looking, so Quit shouldn't ask to save; only an edit (reordering, page numbers, removing pages, …) should. In a project never saved and with nothing to undo, adding scans now registers no undo action (`ProjectDocument.changeUnlessOnlyLooking`), so it can't be undone either; the next edit is undoable and saving then includes the scans. In a saved project, or after an edit, adding scans is an ordinary undoable change.
- [x] File ▸ Open Recent in two sections, modeled on BBEdit's (Steve, 2026-12-16; built 2026-12-17): "Projects" (the system's recent documents) and "Scans" (`RecentScans`: bookmarks in user defaults, up to 20, recorded when scans are added), each under a header with its file-type icon, sorted by name; a repeated name is followed by " — 📁 ~/its/folder"; missing files are left out; then Clear Menu (clears both). Choosing a scan adds it to the project in the front window, or to a new project if none is open. `OpenRecentMenu` replaces the submenu of AppKit's Open Recent item, and puts it back whenever a menu opens in case SwiftUI rebuilt the menu bar. Tested from inside the app (screen locked): the menu's items, both scan cases and opening a project; how it looks still to check. **Fixed 2026-12-17:** the whole Open Recent item was missing from the File menu (Steve). SwiftUI rebuilds the File menu when it opens and keeps AppKit's Open Recent item only while the item still has AppKit's own submenu; replacing the submenu made SwiftUI drop the item. `OpenRecentMenu` now leaves the submenu in place and becomes its delegate, which fills it. Checked with lldb, simulating the File menu's rebuild with and without recent projects: the item stays, and its submenu lists Projects, Scans and Clear Menu. (A first guess, that an empty submenu was hidden, was wrong.)

### Lessons: reordering the sidebar (2026-12-17)

Each of these was tried and failed before the current design (don't go back without re-testing):

- macOS 27's `reorderable()` / `reorderContainer` on the sectioned `List`: a drag started but the drop did nothing.
- `.onMove` per `Section`: the data moved but the `List` kept drawing the rows in their old order.
- Sections keyed on their page order, so they're rebuilt: rows moved, but the list jumped about 40 rows; restoring the `NSScrollView` offset afterwards left it blank.
- **The jump's cause:** after any change, the `List` re-estimates rows it isn't showing at its minimum row height (24 pt by default) instead of their real 64 pt, so the same offset shows other rows. Measured off screen: moving one row jumped from row 62 to row 111; with `defaultMinListRowHeight` 28 to row 105; with 64 (every row's real height) not at all. So every sidebar row, the scan headers too, is exactly `SidebarItem.rowHeight` (64) tall.
- Tested by hosting the real `PageListView` in an off-screen window (compiled with the app's files and the package's `.o` files) and rendering it to PNG, which needs no screen-recording permission, and by real drags with CGEvents (Accessibility permission) while the screen is unlocked.

### Distributing to others (later)

For now the app runs only on Steve's Mac (signed to run locally, no sandbox). Before other volunteers can install it:

1. **Apple Developer Program** membership ($99/year) for a Developer ID certificate.
2. **Sign with Developer ID and notarize** (`xcodebuild archive`, then `notarytool submit --wait` and `stapler staple`), and distribute as a `.dmg` or `.zip`. Without notarization, Gatekeeper blocks the app.
3. **Minimum macOS:** the app uses macOS 27 APIs (the new `Document` protocol). If volunteers have older Macs, the document layer would need to move to `ReferenceFileDocument` (macOS 14+) and newer SwiftUI features would need fallbacks. Decide once we know which macOS versions they run.
4. **Mac App Store** (optional; Developer ID is simpler): needs the App Sandbox, so scans must be referenced with security-scoped bookmarks, plus App Review.
5. Add an app icon, version numbering and a short user guide.

---

## 6. Testing strategy

- **Synthetic pages with known distortions:** generated staves warped by set amounts. Tests check that the recovered geometry matches within tolerance. These run on Linux and macOS.
- **Real scans:** the licensed sample PDFs in `TestData/`, checked page by page with `Scripts/validate_scans.py` (macOS and a release build). The "after" numbers are measured on the written PDFs. It records the remaining tilt and bend of every music page and which pages were left unchanged. Re-run it after any algorithm change and commit the updated `Validation/` files.
- **Measurement tool:** the same tilt and curvature measurement used in section 3, run on the output, serves as a regression metric.
- **Manual review:** debug overlays and, later, the swipe preview.

---

## 7. Milestones

1. **M1 — Core algorithm:** package skeleton, synthetic tests, straightening working on raw images. *(Linux and macOS)* **Done 2026-12-14** (CI green on Linux and macOS).
2. **M2 — CLI:** PDF in, PDF out, report, debug overlays; validated on the sample file. **Done 2026-12-14.**
3. **M3 — App shell:** packet projects, open, process, preview (basic before/after), export. Design in section 5. **Done 2026-12-14.**
4. **M4 — Feature D (full before/after preview):** side-by-side mode, outcome labels, Go to Page / Go to Scan Page; builds on M3's swipe comparison (section 4, Feature D). **Done 2026-12-14.**
5. **Feature B (page numbers):** finding numbers and songs (B1), the review screen, drawing approved numbers on export (B2). **Done 2026-12-17**, reviewed and merged into `main`.
6. **Features E (edge marks), I (page numbers by hand) and J (erasing by hand).** **Done** 2026-12-21, 2026-12-23 and 2026-12-27, reviewed and merged into `main`.
7. **Feature C (printing and tablet versions).** **Done** 2026-12-27, reviewed and merged into `main`.
8. **Remaining preliminary features:** F, G, K, in an order chosen once their requirements are written up.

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
| 2026-12-14 | Seven more licensed scans added (TestData is now ~183 MB, past the ~100 MB point set for Git LFS). Moving TestData to Git LFS rewrites history, so it was left to Steve (done; see below). |
| 2026-12-14 | M1 merged into `main`. `TestData/` moved to **Git LFS** with history rewritten (`git lfs migrate import`), so the PDFs are in LFS in every commit. GitHub Free includes 10 GiB of LFS storage and 10 GiB/month of bandwidth; CI doesn't fetch LFS files. |
| 2026-12-14 | macOS job dropped from CI: GitHub's macOS runners had capacity problems (a job waited 15 min and was never started). CI runs the Linux core tests; macOS builds and tests run locally. |
| 2026-12-14 | Straightening uses a refinement pass by default, with both corrections combined into one resample. Staff lines are snapped to whole pixel rows so faint lines don't fade. |
| 2026-12-14 | M2 writes PDFs with a Quartz PDF context: JPEG data passes through unchanged, so unchanged pages are byte-identical and straightened pages are compressed once. Pages that aren't a single image are copied unchanged instead of re-rendered. |
| 2026-12-14 | Default JPEG quality is 50 on ImageIO's scale (≈ libjpeg 79): about +50% for JPEG pages and no visible loss. 90 (≈ libjpeg 95) nearly tripled file sizes. Steve may want a different trade-off. |
| 2026-12-14 | Dragging individual pages to reorder is dropped for now: Steve rarely needs it. Reordering whole scans (context menu) stays. |
| 2026-12-14 | JPEG quality is a per-project setting in the inspector, not an app preference: it is saved with the packet so re-exporting gives the same file. |
| 2026-12-14 | Validation no longer needs poppler: it runs `score-prep straighten` and measures the written PDF with `score-prep analyze`. |
| 2026-12-14 | Default JPEG quality 50 confirmed by Steve. |
| 2026-12-14 | App design (M3): a document is a **packet** of one or more scanned PDFs, saved as a small `.scoreprep` project (bookmarks to the scans plus per-page decisions); processing results are recomputed, not saved. The app is for Steve's Mac only for now: macOS 27, no sandbox, signed to run locally. Distribution steps are listed in section 5. |
| 2026-12-14 | M3 done and merged into `main` after Steve tested it on real packets. Feature D (full before/after preview) is **M4**; the other preliminary features follow as M5+. |
| 2026-12-14 | App identifiers moved to Steve's domain: bundle ID `com.harmonyridgesoftware.score-prep`, project document type `com.harmonyridgesoftware.score-prep.project` (extension still `.scoreprep`). Changing the bundle ID resets the app's Open Recent list. The team ID stays in the gitignored `App/Signing.local.xcconfig`, never in `project.pbxproj`. |
| 2026-12-14 | Feature H added (Preliminary): white out crossed-off stanzas. Samples: Fall 2025 pp. 1–9, Fall 2026 part 2 pp. 22–30. |
| 2026-12-14 | M4 (Feature D) done and merged into `main`: side-by-side mode, outcome labels, Go to Page / Go to Scan Page. Onion skin and difference modes stay as ideas until Steve asks for them. |
| 2026-12-14 | App icon: a white gridded card with a staff, lavender crop brackets and line-end dots (`#A16FF6`), and a green spirit-level vial on the middle line, on a violet gradient (`#5F3C9A → #2F1A42`). Chosen from six rounds of mock-ups. Built as a Liquid Glass icon in Icon Composer (`App/ScorePrep/AppIcon.icon`); the layers and their settings are in `App/IconSource/`. Only the vial is fully glass, with refraction on macOS 27. |
| 2026-12-15 | Feature B requirements started: page numbers are per song; every music page except a song's title page gets one; preferred position is the top outer corner (upper right on odd pages, upper left on even). Examples to come from Steve. |
| 2026-12-16 | Feature B examples analyzed. Apple Vision misses lone digits, so existing page numbers will be found by our own margin-mark detection plus fitting each song's +1 sequence, with Vision as one reader among others. Questions for Steve listed under Feature B. |
| 2026-12-16 | Feature B answers recorded (see Feature B). B1, finding existing numbers and songs without changing pages, is built first on branch `feature-b-page-numbers`; drawing and whiting out wait for the style questions. Vision reads lone digits when each is pasted after a typeset "p.". |
| 2026-12-16 | B1 built (branch `feature-b-page-numbers`): `score-prep page-numbers` finds printed numbers (own margin-mark detection, Vision with a "Page" prefix), fits each song's sequence, and reports found / inferred / renumbered / guessed / title / unknown per page. All of Steve's examples pass and are regression tests. Unsure pages are left as unknown or marked guessed rather than numbered confidently. |
| 2026-12-16 | Page-number changes are always shown to Steve as proposals and applied only after he approves them; nothing is drawn or whited out without that review. fa25 p. 151 is a new song (no title page) numbered from the publisher's 24. |
| 2026-12-16 | Added page numbers imitate the publisher's font, size and position closely enough not to draw attention; numbers in the inner corner move to the outer corner; blank folder-layout pages get no number. |
| 2026-12-16 | Page-number review screen built before drawing (B2): proposals are shown per song with the change for each page, edits are saved per page on top of the automatic plan, and an approval snapshot is saved in the project; drawing will apply only what matches it. |
| 2026-12-16 | A page can be left as it is while keeping its number (`leaveAsIs`), rather than left unnumbered: Leave Unnumbered would break the song's count when a printed number simply wasn't found. |
| 2026-12-16 | Faint thin digits (sp25-2 p. 1's "4") are read by thickening the ink, but only as a last try for corner marks that don't read otherwise, so marks that already read are unaffected. On all 733 pages, unknown went from 10 to 4, guessed from 10 to 7 and found from 575 to 583; no page's number changed for the worse. |
| 2026-12-16 | Changes are shown on the "after" side as boxes (dashed red for whited out, blue for the new number, an arrow for a move) with an onion skin inside; holding Space shows the original. Chosen from mockups: the onion skin alone vanishes at fit size and is jumbled where old and new overlap; boxes alone don't show what changes. Screen only, never exported. |
| 2026-12-16 | B2 never draws over ink or next to an unread number-sized mark; such pages show a problem in the review and are left as they are. Most of B1's "add" proposals turned out to be printed numbers it didn't read, so drawing them would have doubled the number. |
| 2026-12-16 | Added numbers are placed relative to the page's own staves (inset from the staves' end, rise above the first staff), taken per song from its printed numbers; font and weight are matched by shape against Times and Helvetica, regular and bold. |
| 2026-12-16 | Dragging pages to reorder them is back (reverses the 2026-12-14 decision): scans sometimes have pages out of order (sp26 pp. 72–73 are printed 68 and 67). A move is one undoable change; pages keep their analysis and edits, and page numbers are re-proposed in the new order (so an earlier approval needs approving again). The sidebar became a flat list (scan headers as rows) with one `onMove`, and every row is 64 pt tall; see the lessons below. |
| 2026-12-17 | Opening scans in a new, unsaved project isn't an edit: Quit asks to save only after a real change (reordering, page-number edits, removing pages, …). Adding those scans can't be undone, since there's nothing to undo to. |
| 2026-12-17 | The project window's place is saved by our own `WindowPlacement` (frame plus full screen), not AppKit's frame autosave, which dropped zoomed windows and windows on a display above the main one. |
| 2026-12-17 | Straightened pages are moved by whole pixels when the rotation would push ink near an edge off the page (page numbers close to the top, sp26 pp. 17–27). The paper's own edge, specks and long thin lines don't count, so pages aren't moved for them. The page size never changes. |
| 2026-12-17 | Feature B is done and ready for code review (Steve: B2 "looking great"). Manual edits on the page become their own feature, I, since they may go beyond page numbers. |
| 2026-12-17 | A number cut off at the top edge is redrawn where it was, just below the edge, unless at least 80% of a digit's height shows and Vision reads it as the number (then it is printed, not read). Redrawing a nearly whole number would be harmless; leaving a cut one would not. |
| 2026-12-17 | B1's reading is good enough: its inferred numbers matched the printed ones on every page checked. A number to add next to an unread number-sized mark is treated as printed, not read (no change, no warning), not as a problem to review. |
| 2026-12-17 | Code-review fixes for B2: removing a letter never pads its white-out into the kept digits; a "9A" read as one mark uses its digits-only part (or ends the digits where the letter begins); only number-sized ink at the top edge counts as a cut-off number's remains (≤ 1.2 digits tall, ≤ the number plus a digit wide), so notes reaching the edge aren't erased; the page's ink offset is worked out on the page as exported (old number whited out, new number's box as ink), and the new number is kept a pixel inside the page. On fa26-1 the same 6 numbers are drawn; the 5 pages with redrawn cut-off numbers move 2 px less, with the numbers whole. |
| 2026-12-17 | Holding Space shows the page as it was only on a page with a page-number change; elsewhere Space works as usual (scrolls, presses a focused button), and on a focused AppKit control it works the control. A page whose page numbers couldn't be read (a Vision error) says so in the review and is left as it is, rather than showing "Something is in the way". |
| 2026-12-17 | Feature B merged into `main` after code review (REVIEW.md) and the fixes from it. |
| 2026-12-17 | Side by side: the panes are kept a point away from the sidebar, inspector and toolbar. A SwiftUI scroll view touching them extends underneath (the right pane's ran 300 pt under the inspector, clipped by the pane), so with "Show scroll bars: Always" the bars were drawn over the page (Steve). Measured in the app: each pane's scroll view is now exactly the pane, with no insets. |
| 2026-12-17 | Holding ← shows only what is removed (in red), holding → only what is added (in blue), on the "after" side, held like Space (Steve). |
| 2026-12-17 | Feature E narrowed to copy edges and scanner shadows, automatic with a per-page switch, shown with the hold keys; false positives matter most and misses go to Feature I. Specks, punch-hole ghosts, backgrounds and bleed-through are out of scope (Steve). |
| 2026-12-18 | Feature E finds lines, bands and edge-touching shadows only outside the music block (staves + 3 staff spaces beside, 8 above and below), each only if nothing else is next to it, past its ends, or between it and the edge. Tuned on all 733 pages: pedal brackets and a dashed "Ped." line were the false positives seen, and are now left alone. Corner wedges, whole frames and light gradients are left to Feature I. |
| 2026-12-18 | The review mode is now "Review" (toolbar button and list heading; View > Review Changes), since its Changes list also shows edge marks; the approve button is "Approve Page Numbers…", as only page numbers need approving (Steve). |
| 2026-12-18 | Edge marks are on by default for every page (also in older projects); they are marked on the page, with the hold keys, only while reviewing page numbers, as Steve asked. |
| 2026-12-18 | Edge marks are never removed from pages without staves, so those pages stay byte-identical (Steve, after code review). Lost: real copy edges on fa25 p. 135 and sp25-1 p. 1, left for Feature I. |
| 2026-12-23 | Feature I is placing page numbers by hand only; erasing by hand is split off as Feature J (Steve). What Feature E leaves for manual fixing now goes to J. |
| 2026-12-23 | Numbers placed by hand: green on screen, dragged from a best guess, overlap allowed, always the song's font and size (Steve). |
| 2026-12-23 | A best guess isn't exported until it is dragged or kept with Keep Here, even if page numbers are approved: 7 of the 17 blocked pages already have their number printed. |
| 2026-12-25 | Feature J: a variable-size brush first, then a tool that erases the mark it touches; in a separate erase mode; not over staves, but between them (Steve). No Béziers; polygons only if big areas prove tedious. |
| 2026-12-25 | The brush fills everything under it with the paper color, and erasing never moves the page. |
| 2026-12-26 | Eraser strokes can be selected and deleted, also in Review (Steve). |
| 2026-12-26 | Mark tool: dragging collects every mark touched, Esc cancels, and ink that is left beats an erased area beside it; small marks nearby aren't picked up by themselves (Steve). B and M choose the tool. |
| 2026-12-27 | Erasures belong to the page image they were made on. If the scan is replaced they are held back, not deleted, until Steve applies or discards them. |
| 2026-12-27 | Feature H (white out crossed-off stanzas) dropped: the erase tools of Feature J cover that need (Steve). |
| 2026-12-27 | Feature C: For Printing adds blank and cover pages so that every song starts on a new sheet with odd pages on the right; For Tablets adds nothing. Never a blank mid-song; the reviewed numbers decide the side. Covers show only the title, in one fixed style (Steve). |
| 2026-12-27 | Feature K added (Preliminary): a text tool for typing onto pages, instead of automatic titles (Steve). |
| 2026-12-27 | Feature C: a title page without a number has the number before the next page's, so if that page is odd the song starts even. Exporting always writes the printing and tablet versions together (Steve). |
| 2026-12-27 | Review: outlined icons for proposed changes, solid for approved ones; the approve button is "Approve All N Changes…" (Steve). |
| 2026-12-28 | Feature I: placing a number by hand also works for moves and replacements, and then whites out the old number (Steve). Changes the 2026-12-23 decision that a placed number whites nothing out. |
