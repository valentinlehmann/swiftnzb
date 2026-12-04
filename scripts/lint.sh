#!/bin/zsh
# SwiftLint over the app, widget, UI tests and packages (rules in .swiftlint.yml).
# `--strict` turns warnings into failures, so CI and a local run agree.
set -e
cd "$(dirname "$0")/.."
command -v swiftlint >/dev/null || { echo "swiftlint not installed: brew install swiftlint"; exit 1; }
swiftlint lint --strict --quiet "$@"
