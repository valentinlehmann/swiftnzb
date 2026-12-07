#!/usr/bin/env python3
"""Run the UI tests end to end and print what each user task cost.

Starts scripts/fake_nntp.py, erases a dedicated "<name> (UI Tests)" simulator per requested model
(created on first use, so your own simulators are never touched), runs the SwiftNZBUITests target on
all of them in parallel, and prints the taps and seconds per task. Erasing is the only clean slate:
servers live in iCloud KVS, which survives uninstalling the app, and the free tier lives in the
keychain. Screenshots, metrics-<device>.jsonl, the xcodebuild log and the result bundle
land in /tmp/swiftnzb-uitests-*/ — under /tmp because the simulated app and test runner can read
and write there, and not inside your home folder.

  scripts/ui_tests.py                                   # iPhone 18 Pro, iPad Pro 13-inch (M5), iPhone Duo
  scripts/ui_tests.py --sim "iPhone 17e"
  scripts/ui_tests.py --only /SwiftNZBUITests/test3PauseResumeCancel
"""
import argparse, glob, json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def simctl(*args, check=True):
    return subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, check=check).stdout


def test_simulators(names):
    """A freshly erased "<name> (UI Tests)" clone of each named model, created on first use."""
    devices = [dict(d, runtime=r) for r, ds in json.loads(simctl("list", "devices", "available", "-j"))
               ["devices"].items() for d in ds]
    # Oldest runtime first, so a name on several runtimes resolves to the newest (the app needs iOS 26).
    devices.sort(key=lambda d: [int(n) for n in re.findall(r"\d+", d["runtime"].rsplit(".", 1)[-1])])
    by_name = {d["name"]: d for d in devices}
    udids = []
    for name in names:
        model = by_name.get(name) or sys.exit(f"no simulator named {name!r}; available: {sorted(by_name)}")
        test = by_name.get(f"{name} (UI Tests)")
        udid = test["udid"] if test else simctl(
            "create", f"{name} (UI Tests)", model["deviceTypeIdentifier"], model["runtime"]).strip()
        simctl("shutdown", udid, check=False)
        simctl("erase", udid)
        simctl("bootstatus", udid, "-b")   # boots, and waits until the system is up to take defaults
        # A fresh device greets the first keyboard with a "slide to type" introduction and offers
        # AutoFill on password fields; either keeps the app from idling and stalls every query.
        for domain, key in [("com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction"),
                            ("com.apple.keyboard.preferences", "DidShowGestureKeyboardIntroduction")]:
            simctl("spawn", udid, "defaults", "write", domain, key, "-bool", "YES")
        # Reduce Motion: XCUITest waits up to a minute per step for animations to settle, and on
        # iPad that wait sometimes never ends.
        simctl("spawn", udid, "defaults", "write", "com.apple.Accessibility", "ReduceMotionEnabled", "-bool", "YES")
        for domain, key in [("com.apple.keyboard.preferences", "KeyboardPrediction"),
                            ("com.apple.WebUI", "AutoFillPasswords")]:
            simctl("spawn", udid, "defaults", "write", domain, key, "-bool", "NO")
        udids.append(udid)
    return udids


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", action="append", help="simulator name (repeatable)")
    ap.add_argument("--only", action="append", default=[], help="test filter appended to SwiftNZBUITests, e.g. /SwiftNZBUITests/test3PauseResumeCancel (later tests build on earlier ones)")
    args = ap.parse_args()
    sims = test_simulators(args.sim or ["iPhone 18 Pro", "iPad Pro 13-inch (M5)", "iPhone Duo"])

    out = tempfile.mkdtemp(prefix="swiftnzb-uitests-", dir="/tmp")
    fixtures = os.path.join(out, "fixtures")
    os.makedirs(fixtures)

    server = subprocess.Popen([sys.executable, os.path.join(ROOT, "scripts", "fake_nntp.py"),
                               "--port", "0", "--out", fixtures], stdout=subprocess.PIPE, text=True)
    try:
        ready = server.stdout.readline().split()
        if ready[:1] != ["READY"]:
            sys.exit(f"fake_nntp.py did not start (exit {server.wait()})")
        port = ready[1]

        subprocess.run(["xcodegen", "generate", "--quiet"], cwd=ROOT, check=True)
        cmd = ["xcodebuild", "test", "-project", "SwiftNZB.xcodeproj", "-scheme", "SwiftNZB",
               "-derivedDataPath", os.path.join(ROOT, ".build", "uitests-dd"),
               "-resultBundlePath", os.path.join(out, "Result.xcresult"),
               *[f"-only-testing:SwiftNZBUITests{o}" for o in args.only or [""]]]
        for udid in sims:
            cmd += ["-destination", f"platform=iOS Simulator,id={udid}"]
        env = dict(os.environ, TEST_RUNNER_FAKE_NNTP_PORT=port,
                   TEST_RUNNER_FIXTURES=fixtures, TEST_RUNNER_ARTIFACTS=out)
        with open(os.path.join(out, "xcodebuild.log"), "w") as log:
            result = subprocess.run(cmd, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    finally:
        server.terminate()

    with open(os.path.join(out, "xcodebuild.log")) as log:
        for line in log:
            # Serial runs print "Test Case", parallel ones "Test case ... on '<device>'".
            if line.startswith(("Test Case", "Test case", "Testing failed on", "** ")) or ": error:" in line:
                print(line.rstrip())
    rows = [json.loads(line) for path in glob.glob(os.path.join(out, "metrics-*.jsonl"))
            for line in open(path) if line.strip()]
    if rows:
        print(f"\n{'device':<34}{'task':<40}{'taps':>5}{'seconds':>9}")
        for r in sorted(rows, key=lambda r: (r["device"], r["task"])):
            print(f"{r['device']:<34}{r['task']:<40}{r['taps']:>5}{r['seconds']:>9.1f}")
    print(f"\nartifacts: {out}")
    sys.exit(result.returncode)


if __name__ == "__main__":
    main()
