"""Capture storefront scenes on a disposable simulator, or reframe a previous run."""
import argparse
import json
from pathlib import Path
import time

from shoot import BUNDLE, HISTORY, container, finished_file, job, jobs_path, launch, sh

ROOT = Path(__file__).resolve().parents[2]
SCENES = ("downloads", "detail", "settings")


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


def capture(app, raw, device):
    def simctl(*args, **kwargs):
        return sh("xcrun", "simctl", *args, **kwargs)

    sim = simctl("create", "SwiftNZB Store", device)
    try:
        simctl("bootstatus", sim, "-b")
        simctl("install", sim, str(app))
        simctl("ui", sim, "appearance", "light")
        simctl("status_bar", sim, "override", "--time", "9:41", "--batteryLevel", "100",
               "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4")
        data = Path(jobs_path(container(sim)))
        data.write_text(json.dumps(demo_jobs()))
        raw.mkdir(parents=True, exist_ok=True)
        for index, scene in enumerate(SCENES, 1):
            launch(sim, scene, demo=True)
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
    parser.add_argument("--device", default="com.apple.CoreSimulator.SimDeviceType.iPhone-17")
    parser.add_argument("--raw-only", action="store_true")
    parser.add_argument("--bezel", type=Path, default=Path.home() / "Downloads/bezel.png")
    parser.add_argument("--background", type=Path, default=Path.home() / "Downloads/background.png")
    parser.add_argument("--width", type=float, default=.82)
    parser.add_argument("--top", type=float, default=-1)
    args = parser.parse_args()
    base = ROOT / ".build/store"
    raw = base / "raw"
    if args.app:
        capture(args.app, raw, args.device)
    if args.raw_only:
        return
    from compose import compose
    out = base / "framed/en-US"
    out.mkdir(parents=True, exist_ok=True)
    for index, scene in enumerate(SCENES, 1):
        name = f"{index:02d}-{scene}.png"
        compose(raw / name, args.bezel, args.background, out / name, args.width, args.top)
        print(out / name)


if __name__ == "__main__":
    main()
