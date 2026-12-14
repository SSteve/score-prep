#!/usr/bin/env python3
"""Run score-prep's straightening over every page of the scans in TestData and report results.

For each PDF page, the embedded scan is extracted with poppler's `pdfimages` (as PPM/PGM),
straightened with `score-prep straighten-image --measure --json`, and measured before and
after. Writes:

  <out>/results.csv   one row per page
  <out>/summary.md    per-file summary and a list of pages that missed the target

Target (see plan.md): worst staff angle < 0.1° and bend < 1 px on every music page.

Requirements: Python 3.9+, poppler (`brew install poppler` on macOS), and a release build:
  swift build -c release
Usage:
  Scripts/validate_scans.py [PDF ...] [--out Validation] [--jobs N] [--overlays DIR]
"""

import argparse
import concurrent.futures as cf
import csv
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ANGLE_TARGET = 0.1   # degrees
BEND_TARGET = 1.0    # pixels

ROOT = Path(__file__).resolve().parent.parent


def page_count(pdf: Path) -> int:
    out = subprocess.run(["pdfinfo", str(pdf)], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        if line.startswith("Pages:"):
            return int(line.split()[1])
    raise RuntimeError(f"cannot read page count of {pdf}")


def image_list(pdf: Path) -> dict:
    """Page number -> list of (width, height, color, bits per component, encoding, x-ppi)."""
    out = subprocess.run(["pdfimages", "-list", str(pdf)], capture_output=True, text=True, check=True).stdout
    pages: dict = {}
    for line in out.splitlines()[2:]:
        f = line.split()
        if len(f) >= 13 and f[2] == "image":
            pages.setdefault(int(f[0]), []).append((int(f[3]), int(f[4]), f[5], f[7], f[8], f[12]))
    return pages


def process_page(binary: Path, pdf: Path, page: int, images: list, overlays: Path | None) -> dict:
    row = {"file": pdf.name, "page": page}
    if len(images) != 1:
        row.update(action="skipped", reason=f"{len(images)} images on page")
        return row
    w, h, color, bpc, enc, ppi = images[0]
    row.update(width=w, height=h, color=color, bpc=bpc, encoding=enc, dpi=ppi)
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["pdfimages", "-f", str(page), "-l", str(page), str(pdf), f"{tmp}/p"], check=True)
        files = sorted(p for p in Path(tmp).iterdir() if p.suffix in (".ppm", ".pgm", ".pbm"))
        if len(files) != 1:
            row.update(action="skipped", reason="could not extract image")
            return row
        src = files[0]
        out_suffix = ".pgm" if src.suffix == ".pbm" else src.suffix  # 1-bit input comes back as gray
        cmd = [str(binary), "straighten-image", str(src), "-o", f"{tmp}/out{out_suffix}", "--measure", "--json"]
        overlay = None
        if overlays is not None:
            overlay = Path(tmp) / "overlay.ppm"
            cmd += ["--debug-overlay", str(overlay)]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            row.update(action="error", reason=res.stderr.strip()[:200])
            return row
        m = json.loads(res.stdout)
        r = m["report"]
        before, after = m["before"], m.get("after")
        row.update(
            action=r["action"], reason=r.get("reason") or "",
            staves=r["staffCount"], tilt_deg=round(r["tiltDegrees"], 3),
            warp_px=round(r["maxWarpPixels"], 2), fit_rms_px=round(r["maxFitRMS"], 2),
            before_angle_deg=round(before["maxStaffAngleDegrees"], 3),
            before_bend_px=round(before["maxVerticalExcursionPixels"], 2),
            seconds=round(m["seconds"], 2),
        )
        if after:
            row.update(after_angle_deg=round(after["maxStaffAngleDegrees"], 3),
                       after_bend_px=round(after["maxVerticalExcursionPixels"], 2),
                       after_staves=after["staffCount"])
        if overlays is not None and overlay is not None and needs_review(row):
            overlays.mkdir(parents=True, exist_ok=True)
            shutil.copy(overlay, overlays / f"{pdf.stem} p{page:03d}.ppm")
    return row


def misses_target(row: dict) -> bool:
    return row.get("action") in ("straightened", "rotated-only") and (
        row.get("after_angle_deg", 0) >= ANGLE_TARGET or row.get("after_bend_px", 0) >= BEND_TARGET)


def needs_review(row: dict) -> bool:
    if misses_target(row):
        return True
    if row.get("action") in ("rotated-only", "error", "skipped"):
        return True
    if row.get("action") == "straightened" and row.get("after_staves", row.get("staves")) != row.get("staves"):
        return True
    return False


def fmt(x, digits=2):
    return "–" if x is None else f"{x:.{digits}f}"


def write_summary(rows: list, out: Path, elapsed: float, commit: str) -> None:
    by_file: dict = {}
    for r in rows:
        by_file.setdefault(r["file"], []).append(r)
    lines = ["# Straightening validation", "",
             f"Generated by `Scripts/validate_scans.py` at commit {commit}.",
             f"Target: worst staff angle < {ANGLE_TARGET}° and bend < {BEND_TARGET} px on every music page.", "",
             "Angles are the worst angle anywhere along any staff on the page; bend is the worst "
             "peak-to-peak vertical excursion of a staff's lines. Medians are over straightened pages.", "",
             "| File | Pages | dpi | Straightened | Rotated only | Unchanged | Other | Before: median / worst angle | After: median / worst angle | After: median / worst bend (px) | Missed target |",
             "|---|---|---|---|---|---|---|---|---|---|---|"]
    all_done = []
    for name in sorted(by_file):
        rs = by_file[name]
        done = [r for r in rs if r.get("action") == "straightened"]
        all_done += done
        count = lambda a: sum(1 for r in rs if r.get("action") == a)
        other = len(rs) - count("straightened") - count("rotated-only") - count("unchanged")
        dpis = sorted({r.get("dpi") for r in rs if r.get("dpi")})
        ba = [r["before_angle_deg"] for r in done]
        aa = [r["after_angle_deg"] for r in done if "after_angle_deg" in r]
        ab = [r["after_bend_px"] for r in done if "after_bend_px" in r]
        lines.append(
            f"| {name} | {len(rs)} | {', '.join(dpis)} | {len(done)} | {count('rotated-only')} | {count('unchanged')} | {other} | "
            f"{fmt(statistics.median(ba) if ba else None)}° / {fmt(max(ba) if ba else None)}° | "
            f"{fmt(statistics.median(aa) if aa else None, 3)}° / {fmt(max(aa) if aa else None, 3)}° | "
            f"{fmt(statistics.median(ab) if ab else None)} / {fmt(max(ab) if ab else None)} | "
            f"{sum(1 for r in rs if misses_target(r))} |")
    aa = [r["after_angle_deg"] for r in all_done if "after_angle_deg" in r]
    ab = [r["after_bend_px"] for r in all_done if "after_bend_px" in r]
    lines += ["", f"**All files:** {len(rows)} pages, {len(all_done)} straightened; after straightening, "
              f"median angle {fmt(statistics.median(aa) if aa else None, 3)}°, worst {fmt(max(aa) if aa else None, 3)}°; "
              f"median bend {fmt(statistics.median(ab) if ab else None)} px, worst {fmt(max(ab) if ab else None)} px. "
              f"Run time {elapsed / 60:.1f} min.", ""]

    review = [r for r in rows if needs_review(r) or r.get("action") == "unchanged"]
    lines += ["## Pages to review", "",
              "Pages that missed the target, were not fully straightened, or were left unchanged "
              "(expected for pages without music).", "",
              "| File | Page | Action | Reason | Staves before / after | Tilt | After angle | After bend (px) |",
              "|---|---|---|---|---|---|---|---|"]
    for r in sorted(review, key=lambda r: (r["file"], r["page"])):
        lines.append(f"| {r['file']} | {r['page']} | {r.get('action')} | {r.get('reason', '')} | "
                     f"{r.get('staves', '–')} / {r.get('after_staves', '–')} | {fmt(r.get('tilt_deg'))}° | "
                     f"{fmt(r.get('after_angle_deg'), 3)} | {fmt(r.get('after_bend_px'))} |")
    (out / "summary.md").write_text("\n".join(lines) + "\n")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("pdfs", nargs="*", type=Path, help="PDFs to check (default: TestData/*.pdf)")
    ap.add_argument("--out", type=Path, default=ROOT / "Validation")
    ap.add_argument("--binary", type=Path, default=ROOT / ".build/release/score-prep")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--overlays", type=Path, help="write debug overlays of pages needing review here")
    args = ap.parse_args()

    pdfs = args.pdfs or sorted((ROOT / "TestData").glob("*.pdf"))
    if not args.binary.exists():
        print(f"{args.binary} not found; run `swift build -c release` first", file=sys.stderr)
        return 1
    for tool in ("pdfinfo", "pdfimages"):
        if shutil.which(tool) is None:
            print(f"{tool} not found; install poppler", file=sys.stderr)
            return 1

    start = time.time()
    rows = []
    with cf.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = []
        for pdf in pdfs:
            images = image_list(pdf)
            for page in range(1, page_count(pdf) + 1):
                futures.append(pool.submit(process_page, args.binary, pdf, page, images.get(page, []), args.overlays))
        for i, fut in enumerate(cf.as_completed(futures), 1):
            rows.append(fut.result())
            if i % 25 == 0 or i == len(futures):
                print(f"{i}/{len(futures)} pages", file=sys.stderr)
    rows.sort(key=lambda r: (r["file"], r["page"]))
    elapsed = time.time() - start

    args.out.mkdir(parents=True, exist_ok=True)
    fields = ["file", "page", "width", "height", "color", "bpc", "encoding", "dpi", "action", "reason", "staves",
              "after_staves", "tilt_deg", "warp_px", "fit_rms_px", "before_angle_deg", "before_bend_px",
              "after_angle_deg", "after_bend_px", "seconds"]
    with open(args.out / "results.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
    commit = "`" + subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"],
                            capture_output=True, text=True).stdout.strip() + "`"
    dirty = subprocess.run(["git", "-C", str(ROOT), "status", "--porcelain", "--", "Sources", "Package.swift"],
                           capture_output=True, text=True).stdout.strip()
    if dirty:
        commit += " plus uncommitted source changes"
    write_summary(rows, args.out, elapsed, commit)
    misses = sum(1 for r in rows if misses_target(r))
    print(f"{len(rows)} pages in {elapsed / 60:.1f} min; {misses} missed the target. See {args.out}/summary.md")
    return 0


if __name__ == "__main__":
    sys.exit(main())
