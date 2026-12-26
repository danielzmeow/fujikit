"""Offline, experimental calibration and approximation of rendered looks."""

import argparse
import json
from pathlib import Path

from .discover import discover
from .pipeline import demo, evaluate, preview, save, sheet


def main(argv=None):
    parser = argparse.ArgumentParser(prog="fujibench", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    find = commands.add_parser("discover", help="create a private inventory of matched files")
    find.add_argument("--raw-dir", required=True, type=Path)
    find.add_argument("--jpeg-dir", required=True, action="append", type=Path)
    trial = commands.add_parser("demo", help="run a synthetic self-test")
    run = commands.add_parser("evaluate", help="compare looks using grouped cross-validation")
    run.add_argument("inventory", type=Path)
    render = commands.add_parser("preview", help="make a low-resolution approximation")
    render.add_argument("profile", type=Path)
    render.add_argument("raf", type=Path)
    contact = commands.add_parser("sheet", help="compare fitted looks on additional RAFs")
    contact.add_argument("--profile", required=True, action="append", type=Path)
    contact.add_argument("rafs", nargs="+", type=Path)
    check = commands.add_parser("check", help="test frozen profiles against new camera pairs")
    check.add_argument("inventory", type=Path)
    check.add_argument("--training", required=True, type=Path, help="original training inventory")
    check.add_argument("--profile", required=True, action="append", type=Path)
    donor = commands.add_parser("donor", help="count candidate uncompressed X100VI RAFs offline")
    donor.add_argument("--raw-dir", type=Path, required=True)
    sensor = commands.add_parser("sensor", help="verify synthetic X100VI mosaics offline")
    sensor.add_argument("--donor", required=True, type=Path, help="raw.pixls.us file 7300 only")
    sensor.add_argument("--keep-fixtures", action="store_true",
                        help="retain private test files with original preview and metadata")
    plan = commands.add_parser("charts", help="rehearse a synthetic chart layout and holdout")
    compare = commands.add_parser("compare", help="test sRGB and camera RGB on identical folds")
    compare.add_argument("inventory", type=Path)
    for p in (run, trial, check, compare):
        p.add_argument("--report", action="store_true", help="include private HTML with photos")
    for p in (find, trial, run, render, contact, check, plan, compare, donor, sensor):
        p.add_argument("--out", type=Path, required=True,
                       help="new directory" if p in (trial, run, check, plan, compare, sensor) else "new file")
    args = parser.parse_args(argv)
    if args.out.exists() or args.out.is_symlink():
        parser.error("Output already exists. Choose a new destination")
    try:
        if args.command == "sensor":
            from .sensor import run as run_sensor
            summary = run_sensor(args.donor, args.out, keep_fixtures=args.keep_fixtures)
            print(f"Synthetic only · {summary['pages']} pages · "
                  f"{summary['mosaic_pixels']:,} sensor values verified · "
                  f"{summary['patches']:,} patch centers · no camera test")
            if args.keep_fixtures:
                print("Private fixtures preserve the donor preview and metadata.")
            return
        if args.command == "donor":
            from .donor import inspect_folder
            stats = inspect_folder(args.raw_dir)
            save(args.out, stats)
            print(f"{stats['files']} files · {stats['uncompressed']} uncompressed candidates · "
                  f"{stats['lossless']} lossless compressed · metadata only")
            return
        if args.command == "charts":
            from .rehearsal import rehearse
            stats = rehearse(args.out)
            print(f"Synthetic layout only · {stats['train']} training colors · "
                  f"{stats['holdout']} held out · {stats['checked']} placements verified")
            return
        if args.command == "compare":
            from .compare import compare as paired_comparison
            summary = paired_comparison(args.inventory, args.out, args.report)
            for slug, s in summary["looks"].items():
                print(f"{slug} · {s['pairs']} pairs · {s['groups']} groups · "
                      f"{s['excluded']} excluded · {s['metric']} · sRGB {s['srgb']:.3f} · "
                      f"camera RGB {s['camera']:.3f} · camera RGB wins {s['camera_wins']}")
            if summary["skipped"]:
                print(f"Skipped {len(summary['skipped'])} looks with fewer than three usable groups.")
            return
        if args.command == "discover":
            result = discover(args.raw_dir, args.jpeg_dir)
            save(args.out, result)
            print("Private inventory. Keep paths local.", result["counts"])
            return
        if args.command == "check":
            from .check import check_profiles
            summary = check_profiles(args.training, args.inventory, args.profile,
                                     args.out, args.report)
            for slug, s in summary["looks"].items():
                print(f"{slug} · {s['pairs']} new pairs · {s['excluded']} excluded · "
                      f"{s['metric']} · frozen LUT {s['lut']:.2f} · all blocks {s['all_blocks']:.2f}")
            return
        if args.command == "sheet":
            sheet(args.profile, args.rafs, args.out)
            print("Private contact sheet saved locally. Contains photos.")
            return
        if args.command == "preview":
            preview(args.profile, args.raf, args.out)
            print("Approximate sRGB preview saved locally.")
            return
        if args.command == "demo":
            print("Synthetic test only. No camera data.")
            summary = demo(args.out, args.report)
        else:
            summary = evaluate(args.inventory, args.out, args.report)
        for slug, s in summary["looks"].items():
            print(f"{slug} · {s['pairs']} pairs · {s['groups']} groups · {s['excluded']} excluded · "
                  f"{s['coverage']:.1%} median coverage · {s['metric']} · "
                  f"decoded {s['base']:.2f} · affine {s['affine']:.2f} · "
                  f"curves {s['curves']:.2f} · LUT {s['lut']:.2f} · p95 {s['p95']:.2f}")
        if summary["skipped"]:
            print(f"Skipped {len(summary['skipped'])} looks with fewer than three usable groups.")
    except OSError:
        parser.error("Could not access input or output. Check files, parent directory and permissions")
    except (KeyError, TypeError, json.JSONDecodeError):
        parser.error("Invalid inventory or profile")
    except (ValueError, RuntimeError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
