#!/usr/bin/env bash
set -euo pipefail
python3 -m unittest discover -s tool/tests
flutter analyze
flutter test
flutter test --no-pub --enable-vmservice --no-dds \
  --dart-define=NIANXIA_REQUIRE_VM_SERVICE=true test/search_result_retention_test.dart
