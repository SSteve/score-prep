# score-prep

Prepares scanned choir music for distribution. The first feature straightens staff lines:
it corrects pages that were scanned at an angle, whose staff lines splay apart, or whose
lines curve slightly.

See [plan.md](plan.md) for the development plan and status.

## Building

Requires Swift 6 (Xcode 16 or later on macOS).

```sh
swift build -c release
swift test
```

The core library (`ScorePrepCore`) has no Apple-framework dependencies, so it also builds
and tests on Linux.

## Command-line tool

```sh
# Straighten every page of a scanned PDF (macOS). The input is never modified.
score-prep straighten scan.pdf -o scan-straight.pdf
score-prep straighten scan.pdf -o out.pdf --pages 2-55 --jpeg-quality 60 --debug /tmp/overlays

# Straighten one page image (PBM/PGM/PPM everywhere; PNG/JPEG/TIFF on macOS)
score-prep straighten-image page.png -o page-straight.png --debug-overlay page-lines.png --measure

# Measure remaining tilt and curvature of images, or of every page of a PDF
score-prep analyze --staves page-straight.png
score-prep analyze scan-straight.pdf

# Generate a synthetic distorted page for experiments
score-prep synth -o test.ppm --rotation=-0.8 --splay=0.4 --bow=3
```

`straighten` re-encodes each straightened page the way it was stored: JPEG pages as JPEG
(`--jpeg-quality`, default 50 on Apple's scale, about 79 in libjpeg terms), 1-bit pages as
1-bit. Pages without staves, pages outside `--pages` and pages that aren't a single scanned
image are copied unchanged. Page sizes, image resolution, colour profiles and the document's
Creator/Title/Author are kept.

## Test data and validation

`TestData/` holds real scans used to validate the algorithms. The music in them is licensed
by the choir, which allows copies for annotation. The scans are stored in
[Git LFS](https://git-lfs.com): install it (`brew install git-lfs`, then `git lfs install`)
before cloning, or run `git lfs pull` afterwards to download them.

`Scripts/validate_scans.py` straightens every scan and re-measures the output PDFs (macOS, needs
a release build). Results are in `Validation/`.
