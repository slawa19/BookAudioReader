#!/usr/bin/env bash
# Analyzer + tests. The selector and options are passed through to `flutter test`:
#   bash scripts/test.sh                                  # everything
#   bash scripts/test.sh test/reader_test.dart            # one file
#   bash scripts/test.sh test/reader_test.dart --name 'paging'
#   bash scripts/test.sh test/screens_golden_test.dart --update-goldens   # regenerate the screen goldens
# The analyzer always covers the whole project and must report no issues (info included).
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_flutter
cd "${PROJECT_ROOT}"

# --enforce-lockfile: the resolved versions must match pubspec.lock exactly, so a build never picks up newer packages.
lock_hash="$(sha256sum pubspec.lock)"
"${FLUTTER_BIN}" pub get --offline --enforce-lockfile >/dev/null 2>&1 \
  || "${FLUTTER_BIN}" pub get --enforce-lockfile >/dev/null
sha256sum --check --quiet <<< "$lock_hash"

echo "== flutter analyze"
"${FLUTTER_BIN}" analyze --no-pub --fatal-infos --fatal-warnings

echo "== flutter test $*"
"${FLUTTER_BIN}" test --no-pub --reporter compact "$@"
sha256sum --check --quiet <<< "$lock_hash"
