#!/usr/bin/env bash
set -euo pipefail
python3 -m unittest discover -s tool/tests
flutter analyze
# Keep the >512 MiB archive round trip from starving the time-bounded
# scheduler tests on high-core-count laptops. Keep all data and timeouts.
flutter test --concurrency=2
flutter test --no-pub --enable-vmservice --no-dds \
  --dart-define=NIANXIA_REQUIRE_VM_SERVICE=true test/search_result_retention_test.dart
