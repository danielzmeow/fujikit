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
    for p in (run, trial, check):
        p.add_argument("--report", action="store_true", help="include private HTML with photos")
    for p in (find, trial, run, render, contact, check):
        p.add_argument("--out", type=Path, required=True,
                       help="new directory" if p in (trial, run, check) else "new file")
    args = parser.parse_args(argv)
    if args.out.exists() or args.out.is_symlink():
        parser.error("Output already exists. Choose a new destination")
    try:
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
