#!/usr/bin/env python3
"""Compile and exercise the Android starter with only a JDK and Python 3.9+."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile, ZipInfo

HERE = Path(__file__).resolve().parent
NAME = "fuji-usb-android-0.1.0"


def run(*args):
    subprocess.run([str(a) for a in args], check=True)


def build(dest, *sets, sdk=None):
    dest.mkdir()
    sources = sorted(p for s in sets for p in (HERE / "src" / s / "java").rglob("*.java"))
    target = ["--release", "8"] if not sdk else ["-source", "8", "-target", "8", "-bootclasspath", sdk]
    run("javac", *target, "-encoding", "UTF-8", "-Xlint:all,-options", "-Werror", "-d", dest, *sources)


def archive(target, entries):
    with ZipFile(target, "w") as out:
        for name, src in sorted(entries.items()):
            info = ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            out.writestr(info, src.read_bytes() if src else b"")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--android-jar", type=Path, help="Android SDK android.jar for the Android build")
    parser.add_argument("--build-tools", type=Path, help="Android build-tools directory with d8 and aapt2")
    parser.add_argument("--out", type=Path, help="Keep a copy of the AAR in this directory")
    parser.add_argument("--sample-apk", action="store_true", help="Keep the unsigned API 33+ test app")
    args = parser.parse_args()
    if args.sample_apk and not (args.out and args.build_tools):
        parser.error("--sample-apk requires --out and --build-tools")
    if (args.build_tools or args.out) and not args.android_jar:
        parser.error("--out and --build-tools require --android-jar")
    with tempfile.TemporaryDirectory() as scratch:
        tmp = Path(scratch)
        build(tmp / "tests", "main", "test")
        for name in ("usb.RecipeReaderTest", "recipe.BaseRecipeTest", "Example"):
            run("java", "-ea", "-cp", tmp / "tests", "dev.fujikit." + name)
        if not args.android_jar:
            return

        prod = tmp / "prod"
        build(prod, "main", "android", sdk=args.android_jar)
        license_file = HERE / "LICENSE"
        if not license_file.exists():
            license_file = HERE.parents[1] / "LICENSE"
        classes = {p.relative_to(prod).as_posix(): p for p in prod.rglob("*.class")}
        if "dev/fujikit/usb/AndroidRecipeReader.class" not in classes:
            raise RuntimeError("Missing Android adapter")
        if any("Test" in p or "SimulatedCamera" in p for p in classes):
            raise RuntimeError("Test classes in library")
        jar = tmp / "classes.jar"
        archive(jar, {**classes, "META-INF/LICENSE": license_file})
        aar = tmp / (NAME + ".aar")
        archive(aar, {"AndroidManifest.xml": HERE / "src/android/AndroidManifest.xml",
                      "classes.jar": jar, "R.txt": None})
        # Substitute just the platform calls, keeping the actual SDK-compiled adapter.
        fake = tmp / "fake"
        fake.mkdir()
        cp = os.pathsep.join(map(str, (jar, tmp / "tests")))
        run("javac", "--release", "8", "-Xlint:all", "-Werror", "-cp", cp, "-d", fake,
            *sorted((HERE / "checks/usb-platform").rglob("*.java")))
        run("java", "-ea", "-cp", str(fake) + os.pathsep + cp, "android.hardware.usb.PlatformTest")

        sample = tmp / "sample"
        sample.mkdir()
        run("javac", "-source", "8", "-target", "8", "-bootclasspath", args.android_jar,
            "-Xlint:all,-options", "-Werror", "-encoding", "UTF-8", "-cp", jar, "-d", sample,
            HERE / "sample/InspectActivity.java")
        if args.build_tools:
            run(args.build_tools / "aapt2", "link", "-I", args.android_jar, "--manifest",
                HERE / "sample/AndroidManifest.xml", "-o", tmp / "sample.apk")
            dex = tmp / "dex"
            dex.mkdir()
            d8 = args.build_tools / ("d8.bat" if os.name == "nt" else "d8")
            run(d8, "--min-api", 21, "--lib", args.android_jar, "--output", dex, jar)
            if not (dex / "classes.dex").stat().st_size:
                raise RuntimeError("Empty DEX")
            app = tmp / "app"
            app.mkdir()
            run(d8, "--min-api", 33, "--lib", args.android_jar, "--output", app, jar,
                *sorted(sample.rglob("*.class")))
            with ZipFile(tmp / "sample.apk", "a") as apk:
                apk.write(app / "classes.dex", "classes.dex")
            print("Sample manifest linked and unsigned test APK assembled.")
        if args.out:
            args.out.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(aar, args.out / aar.name)
            if args.sample_apk:
                run(args.build_tools / "zipalign", "-f", "4", tmp / "sample.apk",
                    args.out / "inspector-unsigned.apk")
        print(hashlib.sha256(aar.read_bytes()).hexdigest(), aar.name)


if __name__ == "__main__":
    main()
