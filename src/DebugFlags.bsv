// DEPRECATED -- intentionally contains no `define and no `include.
//
// Debug flags now live in the ONE file that uses them, declared inline at the
// top (see CHECKLIST [T12]). The monolithic version of this header was included
// by 79 files while a typical file needs exactly one flag, so flipping any flag
// forced a full ~61-module rebuild (40-70 min). That dominated the cost of the
// 2026-08-25 debugging session.
//
// To flip a flag: edit the file that declares it.
//     grep -rn 'define DEBUG_<NAME>' src
//
// Exceptions, both deliberate:
//   DebugFlagsShared.bsv  - the 3 flags referenced by more than one file
//                           (DEBUG_COMMITTOFIFO, DEBUG_INTERCONNECT,
//                            DEBUG_PROMOTE_OUTER), kept together so duplicate
//                           definitions cannot drift apart.
//   DebugCommon.bsv       - `get_time()` and PMU_PERF_COUNTERS_DISPLAY, which
//                           are not per-module flags.
//
// A full list of flags and their original defaults is preserved in
// DebugFlags.bsv.orig.
