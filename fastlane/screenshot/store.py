"""Capture storefront scenes on a disposable simulator, or reframe a previous run."""
import argparse
import json
import os
import subprocess
import tempfile
from pathlib import Path
import time

from shoot import BUNDLE, HISTORY, container, finished_file, job, jobs_path, launch, sh

ROOT = Path(__file__).resolve().parents[2]
LOCALE = os.getenv("STORE_LOCALE", "en-US")
LANGUAGE, REGION = LOCALE.split("-")
DEVICES = {
    "iphone": ("iPhone-17", (1206, 2622)),
    "ipad": ("iPad-Pro-13-inch-M5-12GB", (2752, 2064)),
    "duo": ("iPhone-Duo", (2853, 2007)),
}


def demo_jobs():
    jobs = []
    for index, (name, filename, size, age, folder) in enumerate(HISTORY):
        if index == 0:
            name = "Ubuntu Desktop"  # Fits the detail navigation bar.
        file = finished_file(filename, size)
        status = ("downloading", "queued", "completed", "completed")[index]
        if index < 2:
            file["downloadedBytes"] = int(size * 0.62) if index == 0 else 0
        jobs.append(job(name, status, [file], None, added_ago=age + 600,
                        completed_ago=age if index >= 2 else None,
                        folder=folder if index >= 2 else None))
    return jobs


def compatible_runtime(device):
    runtimes = json.loads(sh("xcrun", "simctl", "list", "runtimes", "available", "-j"))["runtimes"]
    matches = [r for r in runtimes if any(d["identifier"] == device for d in r["supportedDeviceTypes"])]
    if matches:
        return max(matches, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"]


def landscape(sim, raw, kind, scenes):
    with tempfile.TemporaryDirectory() as output:
        subprocess.run([
            "xcodebuild", "test-without-building", "-project", "SwiftNZB.xcodeproj", "-scheme", "SwiftNZB",
            "-derivedDataPath", str(ROOT / ".build/screenshots"), "-destination", f"platform=iOS Simulator,id={sim}",
            "-testLanguage", LANGUAGE, "-testRegion", REGION,
            "-parallel-testing-enabled", "NO", "-only-testing:SwiftNZBUITests/StoreLandscapeTests",
        ], env=dict(os.environ, TEST_RUNNER_STORE_OUT=output, TEST_RUNNER_STORE_DEVICE=kind,
                    TEST_RUNNER_STORE_LOCALE=LOCALE), check=True)
        for index, scene in enumerate(scenes, 1):
            name = f"{index:02d}-{scene}.png"
            (raw / name).write_bytes((Path(output) / name).read_bytes())


def capture(app, raw, device, kind, scenes):
    def simctl(*args, **kwargs):
        return sh("xcrun", "simctl", *args, **kwargs)

    runtime = compatible_runtime(device)
    if not runtime and kind == "duo" and os.getenv("GITHUB_ACTIONS") == "true":
        # Some runner images have an older iOS runtime that lacks the Duo.
        subprocess.run(["xcodebuild", "-downloadPlatform", "iOS"], check=True)
        runtime = compatible_runtime(device)
    if not runtime:
        raise RuntimeError(f"No installed runtime supports {device}")
    print(f"Capturing {device} on {runtime}", flush=True)
    sim = simctl("create", "SwiftNZB Store", device, runtime)
    try:
        simctl("bootstatus", sim, "-b")
        if kind == "duo":
            print(simctl("io", sim, "enumerate"), flush=True)
        simctl("install", sim, str(app))
        simctl("ui", sim, "appearance", "light")
        simctl("status_bar", sim, "override", "--time", "9:41", "--batteryLevel", "100",
               "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4")
        data = Path(jobs_path(container(sim)))
        data.write_text(json.dumps(demo_jobs()))
        raw.mkdir(parents=True, exist_ok=True)
        if kind != "iphone":
            return landscape(sim, raw, kind, scenes)
        for index, scene in enumerate(scenes, 1):
            launch(sim, scene, LOCALE.replace("-", "_"), LANGUAGE, demo=True)
            time.sleep(5)
            if list(data.parent.glob("jobs.corrupt-*")):
                raise RuntimeError("The app couldn't read the screenshot fixtures")
            dest = raw / f"{index:02d}-{scene}.png"
            simctl("io", sim, "screenshot", "--type=png", str(dest))
            print(dest, flush=True)
    finally:
        simctl("shutdown", sim, check=False)
        simctl("delete", sim)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path)
    parser.add_argument("--device", help="Override the simulator device type identifier")
    parser.add_argument("--raw-only", action="store_true")
    parser.add_argument("--bezel", type=Path, default=Path.home() / "Downloads/bezel.png")
    parser.add_argument("--background", type=Path, default=Path.home() / "Downloads/background.png")
    parser.add_argument("--width", type=float)
    parser.add_argument("--top", type=float, default=-1)
    args = parser.parse_args()
    base = ROOT / ".build/store"
    kind = os.getenv("STORE_DEVICE", "iphone")
    model, size = DEVICES[kind]
    wide = kind != "iphone"
    if wide:
        base /= kind
    scenes = ("downloads", "import" if wide else "detail", "settings")
    raw = base / "raw"
    if LOCALE != "en-US":
        raw /= LOCALE
    if args.app:
        capture(args.app, raw, args.device or "com.apple.CoreSimulator.SimDeviceType." + model, kind, scenes)
    if args.raw_only:
        return
    from compose import compose
    out = base / "framed" / LOCALE
    out.mkdir(parents=True, exist_ok=True)
    for index, scene in enumerate(scenes, 1):
        name = f"{index:02d}-{scene}.png"
        if wide:
            from PIL import Image, ImageOps
            with Image.open(raw / name) as shot:
                actual = ImageOps.exif_transpose(shot).size
                if actual != size:
                    raise ValueError(f"{kind} expected {size}, got {actual} for {name}")
        width = args.width if args.width is not None else (.88 if wide else .82)
        compose(raw / name, args.bezel, args.background, out / name, width, args.top, output_size=size)
        print(out / name)


if __name__ == "__main__":
    main()
