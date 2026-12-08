#!/usr/bin/env bash
# Copyright (c) Facebook, Inc. and its affiliates.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
git config --global --add safe.directory "$PWD"
# Keep the build path stable to reuse the existing fork compilation cache.
build="$PWD/_build/fork-in-range"
reports="$PWD/_build/fork-parquet-reports"
mkdir -p "$reports"
export CC=/usr/bin/gcc-11 CXX=/usr/bin/g++-11
export CCACHE_BASEDIR="$PWD"
ccache --max-size=2G
ccache --zero-stats
trap 'ccache --show-stats > "$reports/ccache.txt"' EXIT

{
  git rev-parse HEAD
  "$CXX" --version
  cmake --version
  uname -a
} >"$reports/environment.txt"

# Spark XML functions were added after the pinned dependency image was built.
apt-get update 2>&1 | tee "$reports/dependencies.log"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libxml2-dev \
  2>&1 | tee -a "$reports/dependencies.log"

cmake -S . -B "$build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
  -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
  -DVELOX_DEPENDENCY_SOURCE=SYSTEM \
  -DVELOX_MONO_LIBRARY=OFF \
  -DVELOX_BUILD_SHARED=OFF \
  -DVELOX_BUILD_TESTING=ON \
  -DVELOX_BUILD_RUNNER=OFF \
  -DVELOX_ENABLE_BENCHMARKS=OFF \
  -DVELOX_ENABLE_PARQUET=ON \
  -DVELOX_ENABLE_GEO=OFF \
  -DVELOX_ENABLE_REMOTE_FUNCTIONS=OFF \
  -DMAX_HIGH_MEM_JOBS=1 \
  -DMAX_LINK_JOBS=1 \
  2>&1 | tee "$reports/configure.log"

cmake --build "$build" --parallel 2 --target \
  velox_type_test velox_dwio_parquet_reader_test \
  velox_dwio_dwrf_reader_test velox_dwio_orc_reader_test \
  2>&1 | tee "$reports/build.log"

status=0
"$build/velox/type/tests/velox_type_test" \
  "--gtest_output=xml:$reports/type-tests.xml" \
  2>&1 | tee "$reports/type-tests.log" || status=1

(
  cd velox/dwio/parquet/tests/reader
  "$build/velox/dwio/parquet/tests/reader/velox_dwio_parquet_reader_test" \
    --gtest_filter=ParquetReaderTest.*:MetadataTest.*:ParquetSplitRowRangeTest.filter \
    "--gtest_output=xml:$reports/parquet-tests.xml"
) 2>&1 | tee "$reports/parquet-tests.log" || status=1

for format in dwrf orc; do
  (
    cd "velox/dwio/$format/test"
    "$build/velox/dwio/$format/test/velox_dwio_${format}_reader_test" \
      "--gtest_output=xml:$reports/$format-tests.xml"
  ) 2>&1 | tee "$reports/$format-tests.log" || status=1
done

# Fail if an empty filter or missing test suite silently skips validation.
python3 - "$reports" <<'PY' || status=1
import pathlib
import sys
import xml.etree.ElementTree as ET

reports = pathlib.Path(sys.argv[1])
required = {
    "type-tests.xml": set(),
    "parquet-tests.xml": {
        "ParquetReaderTest.shouldIgnoreStatsForParquetMRVersions",
        "MetadataTest.columnChunkAccountsStatisticsHeapOnly",
        "ParquetSplitRowRangeTest.filter",
        "ParquetReaderTest.varcharFilters",
        "ParquetReaderTest.filterRowGroups",
    },
    "dwrf-tests.xml": {"TestReader.alwaysTrueFilterKeepsNulls"},
    "orc-tests.xml": {"OrcReaderTest.testOrcReaderSimple"},
}
# Other branches and main may not yet contain the new pruning regressions.
# When present in the source, require them to complete successfully.
for format, suite in (("dwrf", "TestReader"), ("orc", "OrcReaderTest")):
    source = pathlib.Path(f"velox/dwio/{format}/test/ReaderTest.cpp").read_text()
    test = "varcharInRowGroupPruning"
    if f"TEST_F({suite}, {test})" in source:
        required[f"{format}-tests.xml"].add(f"{suite}.{test}")

for filename, names in required.items():
    root = ET.parse(reports / filename).getroot()
    passed = {
        case.attrib["classname"] + "." + case.attrib["name"]
        for case in root.iter("testcase")
        if case.attrib.get("result") == "completed"
        and case.find("failure") is None
    }
    assert passed, f"No completed tests in {filename}"
    assert names <= passed, f"Missing or failed regressions: {names - passed}"
    assert int(root.attrib["failures"]) == 0, f"Failed tests in {filename}"
    print(f"{filename}: {root.attrib['tests']} tests, no failures")
PY

exit "$status"
