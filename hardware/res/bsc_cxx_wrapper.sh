#!/bin/sh
# CXX wrapper for BSC.
# Features (all controllable via env vars):
#   1. Large model_*.cxx (>500k lines) schedule function splitting + parallel compile + ld -r.
#   2. BSC_OPT_PCH (default 1): Cached Clang precompiled header for bluesim_primitives.h.
#   3. BSC_OPT_SEL_O2 (default 1): Compile .cxx files smaller than BSC_OPT_SEL_O2_MAX_MB (default 10)
#      at -O2 while keeping giant MOD_*.cxx files strictly at -O0.
#   4. BSC_OPT_WIDEDATA (default 1): Prepend widedata/include and link -O3 wide_data/mem_alloc/prim_ops
#      into a cached patched libbsprim.a (built via bluesim_opt/widedata/build.sh).
#   5. BSC_OPT_PRIMMOD (default 1): Prepend primmod/include and link -O3 primmod_inst.o
#      into the cached patched libbsprim.a (built via bluesim_opt/primmod/build.sh).
#
# All caches live in BSC_OPT_CACHE_DIR (default ${TMPDIR:-/tmp}/bsc_opt_cache) so the git tree stays clean.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SPLIT_SCRIPT="$SCRIPT_DIR/split_schedule.py"
NPROC=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)

BSC_OPT_PCH="${BSC_OPT_PCH:-1}"
BSC_OPT_SEL_O2="${BSC_OPT_SEL_O2:-1}"
BSC_OPT_SEL_O2_MAX_MB="${BSC_OPT_SEL_O2_MAX_MB:-10}"
BSC_OPT_WIDEDATA="${BSC_OPT_WIDEDATA:-1}"
BSC_OPT_PRIMMOD="${BSC_OPT_PRIMMOD:-1}"
BSC_OPT_CACHE_DIR="${BSC_OPT_CACHE_DIR:-${TMPDIR:-/tmp}/bsc_opt_cache}"

WIDEDATA_DIR="$SCRIPT_DIR/bluesim_opt/widedata"
PRIMMOD_DIR="$SCRIPT_DIR/bluesim_opt/primmod"

# Only activate overlays when enabled AND present on disk
USE_WIDEDATA=0
if [ "$BSC_OPT_WIDEDATA" = "1" ] && [ -x "$WIDEDATA_DIR/build.sh" ]; then
  USE_WIDEDATA=1
fi
USE_PRIMMOD=0
if [ "$BSC_OPT_PRIMMOD" = "1" ] && [ -x "$PRIMMOD_DIR/build.sh" ]; then
  USE_PRIMMOD=1
fi

# Detect clang (for -fbracket-depth and -include-pch)
IS_CLANG=0
BRACKET_FLAG=""
CXX_VER_STR="$(c++ --version 2>/dev/null | head -n 2 || true)"
if printf '%s\n' "$CXX_VER_STR" | grep -qi clang; then
  IS_CLANG=1
  BRACKET_FLAG="-fbracket-depth=4096"
fi

# Portable SHA-256 helper
hash_stdin() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | awk '{print substr($1,1,16)}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print substr($1,1,16)}'
  else
    cksum | awk '{print $1 "_" $2}'
  fi
}

hash_dir() {
  _d="$1"
  if [ -d "$_d" ]; then
    find "$_d" -type f | LC_ALL=C sort | while IFS= read -r _f; do
      printf '%s\n' "$_f"
      cat "$_f"
    done | hash_stdin
  else
    echo "none"
  fi
}

# Acquire a POSIX atomic mkdir lock (safe under -parallel-sim-link N)
acquire_lock() {
  _lockdir="$1"
  _tries=0
  while ! mkdir "$_lockdir" 2>/dev/null; do
    _tries=$(( _tries + 1 ))
    if [ "$_tries" -gt 1200 ]; then
      # Stale lock guard (>120s)
      rmdir "$_lockdir" 2>/dev/null || true
      _tries=0
    fi
    sleep 0.1
  done
}

# Parse command line arguments
IS_COMPILE=0
INPUT=""
OUTPUT=""
BS_INC=""
LIBBSPRIM_ARG=""
LAST_OPT=""
PREV=""

for arg in "$@"; do
  case "$arg" in
    -c) IS_COMPILE=1 ;;
    *.cxx) INPUT="$arg" ;;
    -O0|-O1|-O2|-O3|-Os|-Oz|-Ofast) LAST_OPT="$arg" ;;
    -I*/Bluesim) BS_INC="${arg#-I}" ;;
    */libbsprim.a) LIBBSPRIM_ARG="$arg" ;;
  esac
  if [ "$PREV" = "-o" ]; then
    OUTPUT="$arg"
  elif [ "$PREV" = "-I" ]; then
    case "$arg" in
      */Bluesim) BS_INC="$arg" ;;
    esac
  fi
  PREV="$arg"
done

# ================================================================
# LINK PATH: Patch libbsprim.a when Step 2 (widedata) or Step 3 (primmod) active
# ================================================================
if [ "$IS_COMPILE" = "0" ]; then
  if [ -n "$LIBBSPRIM_ARG" ] && [ -f "$LIBBSPRIM_ARG" ] && [ "$USE_WIDEDATA" = "1" -o "$USE_PRIMMOD" = "1" ]; then
    mkdir -p "$BSC_OPT_CACHE_DIR"
    WD_HASH="off"
    PM_HASH="off"
    [ "$USE_WIDEDATA" = "1" ] && WD_HASH="$(hash_dir "$WIDEDATA_DIR")"
    [ "$USE_PRIMMOD" = "1" ] && PM_HASH="$(hash_dir "$PRIMMOD_DIR")"
    LIB_STAT="$(ls -l "$LIBBSPRIM_ARG" 2>/dev/null || echo "$LIBBSPRIM_ARG")"
    LIB_KEY="$(printf '%s\n%s\nw=%s\np=%s\n' "$CXX_VER_STR" "$LIB_STAT" "$WD_HASH" "$PM_HASH" | hash_stdin)"
    PATCHED_LIB="$BSC_OPT_CACHE_DIR/libbsprim_${LIB_KEY}.a"

    if [ ! -f "$PATCHED_LIB" ]; then
      LOCK_DIR="$BSC_OPT_CACHE_DIR/.lock_lib_${LIB_KEY}"
      acquire_lock "$LOCK_DIR"
      trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT INT TERM
      if [ ! -f "$PATCHED_LIB" ]; then
        TMP_DIR="$BSC_OPT_CACHE_DIR/tmp_lib_${LIB_KEY}_$$"
        mkdir -p "$TMP_DIR"
        cp "$LIBBSPRIM_ARG" "$TMP_DIR/libbsprim.a"
        if [ "$USE_WIDEDATA" = "1" ]; then
          mkdir -p "$TMP_DIR/widedata"
          CXX=c++ "$WIDEDATA_DIR/build.sh" "$TMP_DIR/widedata" >&2
          ar r "$TMP_DIR/libbsprim.a" "$TMP_DIR/widedata"/*.o 2>/dev/null
        fi
        if [ "$USE_PRIMMOD" = "1" ]; then
          mkdir -p "$TMP_DIR/primmod"
          if [ "$USE_WIDEDATA" = "1" ] && [ -d "$WIDEDATA_DIR/include" ]; then
            CXX=c++ "$PRIMMOD_DIR/build.sh" "$TMP_DIR/primmod" "$WIDEDATA_DIR/include" >&2
          else
            CXX=c++ "$PRIMMOD_DIR/build.sh" "$TMP_DIR/primmod" >&2
          fi
          ar r "$TMP_DIR/libbsprim.a" "$TMP_DIR/primmod"/*.o 2>/dev/null
        fi
        ranlib "$TMP_DIR/libbsprim.a"
        mv -f "$TMP_DIR/libbsprim.a" "$PATCHED_LIB"
        rm -rf "$TMP_DIR"
      fi
      rmdir "$LOCK_DIR" 2>/dev/null || true
      trap - EXIT INT TERM
    fi

    # Rebuild argv replacing original libbsprim.a with cached PATCHED_LIB
    NEW_ARGS=""
    # Use positional parameter rebuild to preserve whitespace in paths
    set -- "$@" "__BSC_WRAPPER_END__"
    while [ "$1" != "__BSC_WRAPPER_END__" ]; do
      _a="$1"
      shift
      if [ "$_a" = "$LIBBSPRIM_ARG" ]; then
        set -- "$@" "$PATCHED_LIB"
      else
        set -- "$@" "$_a"
      fi
    done
    shift # drop __BSC_WRAPPER_END__
  fi

  exec c++ $BRACKET_FLAG "$@"
fi

# ================================================================
# COMPILE PATH: Selective -O2, Overlay -I, PCH, and Schedule Splitting
# ================================================================

# Helper: generate cached bluesim_primitives.h shim with angle-bracket includes so -I overlays
# (widedata/include, primmod/include) override stock BSC/lib/Bluesim/ headers instead of being
# bypassed by quoted-#include same-directory lookup.
get_shim_dir() {
  if [ "$USE_WIDEDATA" != "1" ] && [ "$USE_PRIMMOD" != "1" ]; then
    echo ""
    return
  fi
  if [ -z "$BS_INC" ] || [ ! -f "$BS_INC/bluesim_primitives.h" ]; then
    echo ""
    return
  fi
  mkdir -p "$BSC_OPT_CACHE_DIR"
  _bs_h="$(hash_stdin < "$BS_INC/bluesim_primitives.h")"
  _sdir="$BSC_OPT_CACHE_DIR/inc_shim_${_bs_h}"
  _shim="$_sdir/bluesim_primitives.h"
  if [ ! -f "$_shim" ]; then
    _lock="$BSC_OPT_CACHE_DIR/.lock_shim_${_bs_h}"
    acquire_lock "$_lock"
    if [ ! -f "$_shim" ]; then
      mkdir -p "$_sdir"
      sed 's/^\([[:space:]]*#[[:space:]]*include[[:space:]]*\)"\([^"]*\)"/\1<\2>/' \
        "$BS_INC/bluesim_primitives.h" > "${_shim}.tmp.$$"
      mv -f "${_shim}.tmp.$$" "$_shim"
    fi
    rmdir "$_lock" 2>/dev/null || true
  fi
  echo "$_sdir"
}

# Helper: build or fetch cached PCH for a given OPT_FLAG (e.g. -O0 or -O2)
get_pch() {
  _opt="$1"
  _shim_dir="$2"
  if [ "$BSC_OPT_PCH" != "1" ] || [ "$IS_CLANG" != "1" ] || [ -z "$BS_INC" ] || [ ! -f "$BS_INC/bluesim_primitives.h" ]; then
    echo ""
    return
  fi
  mkdir -p "$BSC_OPT_CACHE_DIR"
  _wd_h="off"
  _pm_h="off"
  [ "$USE_WIDEDATA" = "1" ] && _wd_h="$(hash_dir "$WIDEDATA_DIR/include")"
  [ "$USE_PRIMMOD" = "1" ] && _pm_h="$(hash_dir "$PRIMMOD_DIR/include")"
  _bs_h="$(hash_stdin < "$BS_INC/bluesim_primitives.h")"
  _key="$(printf '%s\nopt=%s\nbs=%s:%s\nwd=%s\npm=%s\nshim=%s\n' "$CXX_VER_STR" "$_opt" "$BS_INC" "$_bs_h" "$_wd_h" "$_pm_h" "${_shim_dir:-off}" | hash_stdin)"
  _pch="$BSC_OPT_CACHE_DIR/pch_${_key}.h.pch"

  if [ ! -f "$_pch" ]; then
    _lock="$BSC_OPT_CACHE_DIR/.lock_pch_${_key}"
    acquire_lock "$_lock"
    if [ ! -f "$_pch" ]; then
      _hdr="$BSC_OPT_CACHE_DIR/pch_${_key}.h"
      printf '#include "bluesim_primitives.h"\n' > "$_hdr"
      _tmp="$BSC_OPT_CACHE_DIR/pch_${_key}_$$.pch"
      # Build with exact matching flags and overlay include order (shim -> widedata -> primmod -> BS_INC)
      set -- -x c++-header "$_opt" -Wall -Wno-unused -D_FILE_OFFSET_BITS=64
      [ -n "$_shim_dir" ] && set -- "$@" -I"$_shim_dir"
      [ "$USE_WIDEDATA" = "1" ] && [ -d "$WIDEDATA_DIR/include" ] && set -- "$@" -I"$WIDEDATA_DIR/include"
      [ "$USE_PRIMMOD" = "1" ] && [ -d "$PRIMMOD_DIR/include" ] && set -- "$@" -I"$PRIMMOD_DIR/include"
      set -- "$@" -I"$BS_INC" -Wno-uninitialized -fPIC
      [ -n "$BRACKET_FLAG" ] && set -- "$@" "$BRACKET_FLAG"
      c++ "$@" "$_hdr" -o "$_tmp"
      mv -f "$_tmp" "$_pch"
    fi
    rmdir "$_lock" 2>/dev/null || true
  fi
  echo "$_pch"
}

# Determine effective optimization level for a given .cxx file
choose_opt_for_file() {
  _f="$1"
  _eff="${LAST_OPT:--O0}"
  if [ "$BSC_OPT_SEL_O2" = "1" ] && [ -f "$_f" ]; then
    _bytes=$(wc -c < "$_f" | tr -d ' ')
    _max_bytes=$(( BSC_OPT_SEL_O2_MAX_MB * 1024 * 1024 ))
    if [ "$_bytes" -lt "$_max_bytes" ]; then
      _eff="-O2"
    fi
  fi
  echo "$_eff"
}

# Large model_*.cxx schedule splitting (>500k lines)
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

    # Strip -o OUTPUT, INPUT, and any -O* flags (we set per-part opt cleanly)
    # Build shell-quoted flag string so paths with spaces are preserved.
    COMPILE_FLAGS=""
    SKIP_NEXT=""
    for arg in "$@"; do
      if [ -n "$SKIP_NEXT" ]; then SKIP_NEXT=""; continue; fi
      if [ "$arg" = "-o" ]; then SKIP_NEXT=1; continue; fi
      if [ "$arg" = "$INPUT" ]; then continue; fi
      case "$arg" in
        -O0|-O1|-O2|-O3|-Os|-Oz|-Ofast) continue ;;
      esac
      _qarg="$(printf '%s' "$arg" | sed "s/'/'\\\\''/g")"
      COMPILE_FLAGS="$COMPILE_FLAGS '$_qarg'"
    done

    # Prepend shim + overlay include dirs before BSC's -I.../Bluesim
    SHIM_DIR="$(get_shim_dir)"
    OVERLAY_FLAGS=""
    if [ -n "$SHIM_DIR" ]; then
      _qs="$(printf '%s' "$SHIM_DIR" | sed "s/'/'\\\\''/g")"
      OVERLAY_FLAGS="$OVERLAY_FLAGS '-I$_qs'"
    fi
    if [ "$USE_WIDEDATA" = "1" ] && [ -d "$WIDEDATA_DIR/include" ]; then
      _qw="$(printf '%s' "$WIDEDATA_DIR/include" | sed "s/'/'\\\\''/g")"
      OVERLAY_FLAGS="$OVERLAY_FLAGS '-I$_qw'"
    fi
    if [ "$USE_PRIMMOD" = "1" ] && [ -d "$PRIMMOD_DIR/include" ]; then
      _qp="$(printf '%s' "$PRIMMOD_DIR/include" | sed "s/'/'\\\\''/g")"
      OVERLAY_FLAGS="$OVERLAY_FLAGS '-I$_qp'"
    fi
    _qdir="$(printf '%s' "$DIR" | sed "s/'/'\\\\''/g")"
    COMPILE_FLAGS="$OVERLAY_FLAGS $COMPILE_FLAGS '-I$_qdir'"

    PART_OPT="-O0"
    if [ "$BSC_OPT_SEL_O2" = "1" ]; then
      PART_OPT="-O2"
    fi
    PCH_FILE="$(get_pch "$PART_OPT" "$SHIM_DIR")"
    PCH_FLAG=""
    if [ -n "$PCH_FILE" ]; then
      _qpch="$(printf '%s' "$PCH_FILE" | sed "s/'/'\\\\''/g")"
      PCH_FLAG="-include-pch '$_qpch'"
    fi

    echo "  [cxx_wrapper] Compiling $SPLIT_PARTS split parts in parallel ($PART_OPT)..." >&2

    HELPER="$DIR/_compile_part.sh"
    cat > "$HELPER" <<ENDSCRIPT
#!/bin/sh
BASE="\$1"
eval "c++ $BRACKET_FLAG $PART_OPT $PCH_FLAG $COMPILE_FLAGS -o \"\${BASE}.o\" \"\${BASE}.cxx\""
ENDSCRIPT
    chmod +x "$HELPER"

    ls "$DIR"/schedule_part_*.cxx | sed 's/\.cxx$//' | \
      xargs -P"$NPROC" -L1 "$HELPER" || { rm -f "$HELPER"; exit 1; }
    rm -f "$HELPER"

    echo "  [cxx_wrapper] Compiling stub..." >&2
    eval "c++ $BRACKET_FLAG $PART_OPT $PCH_FLAG $COMPILE_FLAGS -o \"\$DIR/model_stub_tmp.o\" \"\$INPUT\"" || exit 1

    echo "  [cxx_wrapper] Combining with ld -r..." >&2
    ld -r -o "$OUTPUT" "$DIR/model_stub_tmp.o" "$DIR"/schedule_part_*.o || exit 1

    rm -f "$DIR/model_stub_tmp.o" "$DIR"/schedule_part_*.o
    echo "  [cxx_wrapper] Done. Combined .o at $OUTPUT" >&2
    exit 0
  fi
fi

# Standard single-file compilation
EFF_OPT="$(choose_opt_for_file "$INPUT")"
SHIM_DIR="$(get_shim_dir)"
PCH_FILE="$(get_pch "$EFF_OPT" "$SHIM_DIR")"

# Rebuild argv:
#   1. Drop all existing -O* flags and prepend single clean $EFF_OPT (matches PCH exactly)
#   2. Prepend shim + overlay -I dirs before BSC's -I.../Bluesim
#   3. Prepend -include-pch $PCH_FILE if enabled
set -- "$@" "__BSC_WRAPPER_END__"
while [ "$1" != "__BSC_WRAPPER_END__" ]; do
  _a="$1"
  shift
  case "$_a" in
    -O0|-O1|-O2|-O3|-Os|-Oz|-Ofast) ;;
    *) set -- "$@" "$_a" ;;
  esac
done
shift # drop __BSC_WRAPPER_END__

# Now "$@" contains original args without -O*. Prepend our flags in order.
if [ -n "$PCH_FILE" ]; then
  set -- -include-pch "$PCH_FILE" "$@"
fi
if [ "$USE_PRIMMOD" = "1" ] && [ -d "$PRIMMOD_DIR/include" ]; then
  set -- -I"$PRIMMOD_DIR/include" "$@"
fi
if [ "$USE_WIDEDATA" = "1" ] && [ -d "$WIDEDATA_DIR/include" ]; then
  set -- -I"$WIDEDATA_DIR/include" "$@"
fi
if [ -n "$SHIM_DIR" ]; then
  set -- -I"$SHIM_DIR" "$@"
fi
set -- "$EFF_OPT" "$@"

exec c++ $BRACKET_FLAG "$@"
