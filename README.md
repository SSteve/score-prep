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

## Command-line tool (work in progress)

```sh
# Straighten one page image (PPM/PGM everywhere; PNG/JPEG/TIFF on macOS)
score-prep straighten-image page.png -o page-straight.png --debug-overlay page-lines.png

# Measure remaining tilt and curvature
score-prep analyze --staves page-straight.png

# Generate a synthetic distorted page for experiments
score-prep synth -o test.ppm --rotation=-0.8 --splay=0.4 --bow=3
```

Whole-PDF processing (`score-prep straighten in.pdf -o out.pdf`) is milestone M2.

## Test data

`TestData/` holds real scans used to validate the algorithms. The music in them is licensed
by the choir, which allows copies for annotation.
