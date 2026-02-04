#!/usr/bin/env bash
set -uo pipefail

# Usage:
#   ./run_tests.sh [FILE_SUBSTRING] [MODULE_SUBSTRING] [-- extra args to run_tests.py]
#
# - If no arguments are given, all matching tests are run.
# - If FILE_SUBSTRING is given, only tests whose source filename contains it are run.
# - If MODULE_SUBSTRING is given, only tests whose module name contains it are run.
#   (You can pass an empty string "" for FILE_SUBSTRING to filter only by module.)

file_pattern="${1:-}"
module_pattern="${2:-}"
shift $(( $# > 0 ? 1 : 0 )) || true
shift $(( $# > 0 ? 1 : 0 )) || true

exec python3 ./run_tests.py "$file_pattern" "$module_pattern" "$@"