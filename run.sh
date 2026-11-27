#!/bin/bash
# One-command entry point.
#
#   ./run.sh            build and launch Spectra.app
#   ./run.sh test       run the unit tests
#   ./run.sh selftest   validate the data layer against this machine and print the results
#   ./run.sh debug      build and run a debug binary in the foreground
set -euo pipefail
cd "$(dirname "$0")"

if [ -z "${DEVELOPER_DIR:-}" ]; then
  for candidate in /Applications/Xcode.app /Applications/Xcode-beta.app; do
    if [ -d "$candidate/Contents/Developer" ]; then
      export DEVELOPER_DIR="$candidate/Contents/Developer"
      break
    fi
  done
fi

case "${1:-run}" in
  test)
    exec swift test
    ;;
  selftest)
    swift build --product Spectra
    exec "$(swift build --product Spectra --show-bin-path)/Spectra" --selftest
    ;;
  debug)
    swift build --product Spectra
    exec "$(swift build --product Spectra --show-bin-path)/Spectra"
    ;;
  run)
    ./Scripts/build-app.sh release
    exec open build/Spectra.app
    ;;
  *)
    echo "usage: ./run.sh [run|test|selftest|debug]" >&2
    exit 1
    ;;
esac
