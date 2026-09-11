#!/bin/sh
# CXX wrapper for BSC. Intercepts compilation of large model_*.cxx files,
# splits the schedule function, compiles parts in parallel, and combines
# with ld -r so BSC sees a single .o file with multiple small functions.
# For all other files, passes through to the real c++ compiler.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SPLIT_SCRIPT="$SCRIPT_DIR/split_schedule.py"
NPROC=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)

# Parse args to find input .cxx and output .o
INPUT=""
OUTPUT=""
PREV=""
for arg in "$@"; do
  case "$arg" in
    *.cxx) INPUT="$arg" ;;
  esac
  if [ "$PREV" = "-o" ]; then
    OUTPUT="$arg"
  fi
  PREV="$arg"
done

# Check if this is a large model file that needs splitting
if echo "$INPUT" | grep -q "model_mk.*\.cxx" 2>/dev/null; then
  LINES=$(wc -l < "$INPUT" 2>/dev/null || echo 0)
  if [ "$LINES" -gt 500000 ]; then
    DIR=$(dirname "$INPUT")

    echo "  [cxx_wrapper] Large model file detected ($LINES lines). Splitting..." >&2

    # Split the schedule function into enough parts to keep each under ~80K lines
    SPLIT_PARTS=$(( (LINES + 79999) / 80000 ))
    if [ "$SPLIT_PARTS" -lt "$NPROC" ]; then
      SPLIT_PARTS="$NPROC"
    fi
    python3 "$SPLIT_SCRIPT" "$INPUT" "$SPLIT_PARTS" >&2 || exit 1

    # The last part can still contain tens of thousands of reset calls in
    # one function. Extract only the recognized generated reset block; the
    # existing helper preserves the single guard and exact call order.
    # split_schedule.py regenerated the parts and removed stale helper .cxx/.o
    # files. Remove only its companion generated backups/manifests here.
    for PART in "$DIR"/schedule_part_*.cxx; do
      case "$PART" in *_reset_helper_*.cxx) continue ;; esac
      if grep -q 'reset helpers extracted by split_reset_helpers.py' "$PART"; then
        continue
      fi
      if grep -q 'if (do_reset_ticks(simHdl))' "$PART"; then
        rm -f "$PART.reset_helpers.orig" "${PART%.cxx}_reset_helpers.mk"
        python3 "$SCRIPT_DIR/split_reset_helpers.py" "$PART" >&2 || exit 1
      fi
    done

    # Build compile flags (everything except -o OUTPUT and the input file)
    COMPILE_FLAGS=""
    SKIP_NEXT=""
    for arg in "$@"; do
      if [ -n "$SKIP_NEXT" ]; then SKIP_NEXT=""; continue; fi
      if [ "$arg" = "-o" ]; then SKIP_NEXT=1; continue; fi
      if [ "$arg" = "$INPUT" ]; then continue; fi
      COMPILE_FLAGS="$COMPILE_FLAGS $arg"
    done

    # Add include path for schedule_locals.h
    COMPILE_FLAGS="$COMPILE_FLAGS -I$DIR"

    echo "  [cxx_wrapper] Compiling $NPROC split parts in parallel..." >&2

    # Write a compile helper script (avoids xargs arg length limits)
    HELPER="$DIR/_compile_part.sh"
    cat > "$HELPER" <<ENDSCRIPT
#!/bin/sh
BASE="\$1"
c++ $COMPILE_FLAGS -o "\${BASE}.o" "\${BASE}.cxx"
ENDSCRIPT
    chmod +x "$HELPER"

    # Compile parts in parallel
    ls "$DIR"/schedule_part_*.cxx | sed 's/\.cxx$//' | \
      xargs -P"$NPROC" -L1 "$HELPER" || { rm -f "$HELPER"; exit 1; }
    rm -f "$HELPER"

    echo "  [cxx_wrapper] Compiling stub..." >&2

    # Compile the stub (the rewritten model file with calling wrapper)
    c++ $COMPILE_FLAGS -o "$DIR/model_stub_tmp.o" "$INPUT" || exit 1

    echo "  [cxx_wrapper] Combining with ld -r..." >&2

    # Combine stub + parts into a single .o using relocatable link
    ld -r -o "$OUTPUT" "$DIR/model_stub_tmp.o" "$DIR"/schedule_part_*.o || exit 1

    # Clean up intermediates (only the combined .o matters now)
    rm -f "$DIR/model_stub_tmp.o" "$DIR"/schedule_part_*.o

    echo "  [cxx_wrapper] Done. Combined .o at $OUTPUT" >&2
    exit 0
  fi
fi

# Default: pass through to real c++
exec c++ "$@"
