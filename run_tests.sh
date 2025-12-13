#!/usr/bin/env bash
set -uo pipefail

# Usage:
#   ./run_tests.sh [FILE_SUBSTRING] [MODULE_SUBSTRING]
#
# - If no arguments are given, all matching tests are run.
# - If FILE_SUBSTRING is given, only tests whose source filename contains it are run.
# - If MODULE_SUBSTRING is given, only tests whose module name contains it are run.
#   (You can pass an empty string "" for FILE_SUBSTRING to filter only by module.)

file_pattern="${1:-}"
module_pattern="${2:-}"

mkdir -p test_results

fail_count=0

trap 'echo "Interrupted! Killing tests..."; pkill -P $$; exit 130' INT

grep -rH 'module mk[^ ]\+ *(Empty);' --include="*.bsv" . \
  | sed -nE 's|^(.+):.*module (mk[^ ]+) *\(Empty\);|\1 \2|p' \
  | while read -r file module; do
    # Optional filtering by filename and/or module name
    if [[ -n "$file_pattern" && "$file" != *"$file_pattern"* ]]; then
      continue
    fi
    if [[ -n "$module_pattern" && "$module" != *"$module_pattern"* ]]; then
      continue
    fi

    echo "==== Running test for $module from $file ===="
    stdout="test_results/${module}.out"
    stderr="test_results/${module}.err"

    timeout --foreground 240s bash -c "exec make b_all TOPFILE='$file' TOPMODULE='$module'" \
      > "$stdout" 2> "$stderr"
    status=$?

    if [ $status -eq 124 ]; then
      echo "❌ TIMEOUT: $module did not finish in 4 minutes."
      ((fail_count++))
    elif [ $status -ne 0 ]; then
      echo "❌ FAIL: $module build failed with exit code $status. See $stderr"
      ((fail_count++))
    elif grep -qiE "Error:|^Error|Internal.*Error" "$stderr" 2>/dev/null; then
      echo "❌ FAIL: $module encountered errors. See $stderr"
      ((fail_count++))
    else
      echo "✅ PASS: $module built successfully."
    fi
    echo ""
done

if [ $fail_count -ne 0 ]; then
  echo "$fail_count test(s) failed or timed out."
  exit 1
else
  echo "All tests passed successfully."
  exit 0
fi