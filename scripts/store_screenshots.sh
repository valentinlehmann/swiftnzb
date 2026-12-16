#!/bin/bash
# With no assets, capture raw images only. Reuse those with --frame-only.
set -euo pipefail
cd "$(dirname "$0")/.."
assets=fastlane/screenshot/assets
case "${STORE_DEVICE:-iphone}" in
    iphone) ;;
    ipad|duo) assets="$assets/$STORE_DEVICE" ;;
    *) echo "Unknown STORE_DEVICE" >&2; exit 1 ;;
esac
if [[ "${STORE_DEVICE:-iphone}" == iphone && -z "${CI:-}" && ! -f "$assets/bezel.png" && ! -f "$assets/background.png" ]]; then
    assets="$HOME/Downloads"
fi
derived="$PWD/.build/screenshots"
if [[ ${1:-} == --frame-only ]]; then
    shift
else
    xcodegen generate
    build_args=(CODE_SIGNING_ALLOWED=NO build)
    if [[ "${STORE_DEVICE:-iphone}" != iphone ]]; then
        build_args=(build-for-testing)
        frameworks="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer/Library/Frameworks"
        if [[ -f "$frameworks/XCUIAutomation.framework/Headers/XCUIHinge.h" ]]; then
            build_args+=('OTHER_SWIFT_FLAGS=$(inherited) -DHAS_XCUI_HINGE')
        fi
    fi
    xcodebuild -quiet -project SwiftNZB.xcodeproj -scheme SwiftNZB -configuration Debug \
        -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" "${build_args[@]}"
    set -- --app "$derived/Build/Products/Debug-iphonesimulator/SwiftNZB.app" "$@"
    if [[ ! -f "$assets/bezel.png" || ! -f "$assets/background.png" ]]; then
        echo "Capturing raw images only. Add bezel.png and background.png to $assets to frame them."
        exec python3 fastlane/screenshot/store.py --raw-only "$@"
    fi
fi
python=.build/shot-tools/bin/python
if [[ ! -x "$python" ]]; then python3 -m venv .build/shot-tools; fi
"$python" -c 'import PIL' 2>/dev/null || "$python" -m pip install Pillow
exec "$python" fastlane/screenshot/store.py --bezel "$assets/bezel.png" \
    --background "$assets/background.png" "$@"
