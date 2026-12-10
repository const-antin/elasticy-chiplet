package CacheImports;

import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ClientServer::*;
import BRAMCore::*;
import Connectable::*;

import ConfigReg::*;

import CacheTypes::*;
import Parameters::*;
import Types::*;
import L1Cache::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;

import Semi_FIFOF::*;
import AXI4_Types::*;

// ================================================================
// Cache hierarchy parameters
// ================================================================

// Cache geometry is selected at build time by -D CACHE_CFG_<name>. Each preset
// holds total on-chip capacity roughly constant while trading L1 size per PMU
// against shared L2 size, which is the axis the sweeps vary. Line size, ways,
// and port count are shared across presets so only the set counts move.
//
// Changing the preset requires a clean rebuild: build directories are keyed on
// TOPFILE/TOPMODULE, not on BSC_DEFS, so a stale build silently keeps the old
// geometry.
typedef 8  L1_LINE_SIZE;   // tiles per L1 cache line
// 4-way. Was direct-mapped, which is an unusually weak L1 for a baseline and
// left the LRU machinery in L1Cache.bsv (findVictim, touchLRU, lruCounters)
// degenerate at one way. It also interacted badly with shuffle, whose buckets
// are power-of-two-strided regions of the tile space: at one way, two buckets
// at the same offset collide on every switch, so the miss rate would have
// measured my address layout rather than the cache.
typedef 4  L1_NUM_WAYS;
typedef 8  L2_LINE_SIZE;   // tiles per L2 cache line (matches L1)
`ifndef CACHE_L2_WAYS
`define CACHE_L2_WAYS 4
`endif
`ifndef CACHE_L2_BANKS
`define CACHE_L2_BANKS 4
`endif
`ifndef CACHE_L2_MSHRS
`define CACHE_L2_MSHRS 8
`endif
`ifndef CACHE_L2_WRITEBACKS
`define CACHE_L2_WRITEBACKS 4
`endif
typedef `CACHE_L2_WAYS L2_NUM_WAYS;

// Upstream L2 request interfaces, independent of the bank count. Must divide
// L2MUX_NUM_PMU exactly (see PMUS_PER_PORT below).
typedef 4  L2_NUM_PORTS;

// Presets name L1 capacity in TILES per PMU, not in sets, so that changing
// associativity cannot silently change how much storage the baseline has. The
// preset names are historical: CACHE_CFG_256L1 is the geometry that was 256
// sets when the L1 was direct-mapped, i.e. 2048 tiles. Sets are derived below.
// Iso-capacity points: every CACHE_CFG_ISO* below holds total on-chip
// capacity at exactly 221,184 tiles for THIS design's 36 PMUs and varies
// only the L1/L2 split, from 12.5% of the capacity in the L1s to all of it.
//
// The CACHE_CFG_*L1 presets further down do not do that here. They are
// iso-capacity for a SIX-PMU chip -- 98,304 tiles at every one of them --
// and on a 36-PMU design they span 129K to 467K tiles, so sweeping them
// varies total capacity by 3.6x while it varies the split. That is a fine
// thing to measure and a different thing to measure, and the two were being
// confused. These exist so the split can be varied on its own.
//
//   total = 36 * L1_TILES + L2_NUM_SETS * L2_NUM_WAYS * L2_LINE_SIZE
//
// so they must be recomputed if the PMU count changes. The assertion in
// mkL2Subsystem does not cover this; nothing does. Recompute, do not assume.
// Match 36 PMUs * 128 sets * 8 frames = 36,864 data tiles.
// Half private L1, half shared L2. Metadata/area equivalence is not implied.
`ifdef CACHE_CFG_PMU_MATCH
typedef 512   L1_PRESET_TILES;
typedef 1152  L2_LEGACY_SETS;
`elsif CACHE_CFG_PMU_MATCH_L1
typedef 1024  L1_PRESET_TILES;
typedef 0     L2_LEGACY_SETS;  // build with L2_BYPASS
`elsif CACHE_CFG_ISO12
typedef 768   L1_PRESET_TILES;
typedef 12096 L2_LEGACY_SETS;
`elsif CACHE_CFG_ISO25
typedef 1536  L1_PRESET_TILES;
typedef 10368 L2_LEGACY_SETS;
`elsif CACHE_CFG_ISO50
typedef 3072  L1_PRESET_TILES;
typedef 6912  L2_LEGACY_SETS;
`elsif CACHE_CFG_ISO75
typedef 4608  L1_PRESET_TILES;
typedef 3456  L2_LEGACY_SETS;
`elsif CACHE_CFG_ISO100
// All capacity in the L1s. Pair with -D L2_BYPASS; the set count is unused.
typedef 6144  L1_PRESET_TILES;
typedef 1     L2_LEGACY_SETS;
`elsif CACHE_CFG_128L1
typedef 1024  L1_PRESET_TILES;
typedef 5760 L2_LEGACY_SETS;
`elsif CACHE_CFG_256L1
typedef 2048  L1_PRESET_TILES;
typedef 5376 L2_LEGACY_SETS;
`elsif CACHE_CFG_512L1
typedef 4096  L1_PRESET_TILES;
typedef 4608 L2_LEGACY_SETS;
`elsif CACHE_CFG_1024L1
typedef 8192  L1_PRESET_TILES;
typedef 3072 L2_LEGACY_SETS;
`elsif CACHE_CFG_1536L1
typedef 12288 L1_PRESET_TILES;
typedef 1536 L2_LEGACY_SETS;
`else
// Default: the 64-set L1 geometry the frozen ASPLOS snapshot was built with.
typedef 512   L1_PRESET_TILES;
typedef 2304 L2_LEGACY_SETS;
`endif

// Capacity overrides are in tiles, independent of ways and banks. Legacy
// preset set counts described a two-way cache; preserve their byte budgets.
`ifdef CACHE_L1_TILES
 typedef `CACHE_L1_TILES L1_TILES;
`else
 typedef L1_PRESET_TILES L1_TILES;
`endif
`ifdef CACHE_L2_TILES
 typedef `CACHE_L2_TILES L2_TILES;
`else
 typedef TMul#(L2_LEGACY_SETS,16) L2_TILES;
`endif
typedef TDiv#(L2_TILES,TMul#(L2_NUM_WAYS,L2_LINE_SIZE)) L2_NUM_SETS_CFG;
typedef TDiv#(L1_TILES, TMul#(L1_NUM_WAYS, L1_LINE_SIZE)) L1_NUM_SETS;

// Define L2_BYPASS to disable L2 caching (L2_NUM_SETS = 0, direct to off-chip).
// Can also be passed on the bsc command line: -D L2_BYPASS
`ifdef L2_BYPASS
typedef 0 L2_NUM_SETS;
`else
typedef L2_NUM_SETS_CFG L2_NUM_SETS;
`endif

// Off-chip memory parameters
typedef 65536   OC_PHYS_PAGES;     // total physical page frames (large to avoid uninitialized PTE aliasing)
typedef 8       OC_PAGE_SIZE;      // tiles per page
typedef 8       OC_TLB_SIZE;       // TLB entries
// Must be at least 2^(OC_VPN_ID_BITS + OC_VPN_CT_BITS + OC_VPN_PAGE_BITS).
typedef 4194304 OC_MAX_VIRT_PAGES;

// How many distinct tiles one (stream id, compute type) can actually name.
//
// OffChipMemory's getVPN masks the page field to OC_VPN_PAGE_BITS, so a tile
// index at or above this bound wraps to the start of the stream's off-chip
// space -- silently, which the comment at OffChipMemory.bsv:136 warns is
// "near-invisible: two live streams quietly share a physical frame and corrupt
// each other's tiles". The bound cannot be raised: mkOffChipMemory's page table
// is a mkRegFileFull over the whole VPN and its provisos pin vpnBits to exactly
// 22, so widening the page field would demand a register file that cannot be
// built.
//
// The L1 and L2 do NOT mask -- they tag the full CACHE_TILE_IDX_W index -- so
// leaving the wrap to off-chip alone makes the levels disagree: two indices
// this far apart are separate lines on chip and one page off chip. Every
// address the cache backend forms is therefore reduced to this range at the
// point of formation, so all three levels name the same tile.
typedef TExp#(TAdd#(OC_VPN_PAGE_BITS, TLog#(OC_PAGE_SIZE))) CACHE_ADDRESSABLE_TILES;

// ================================================================
// Synthesized L1 Cache
// ================================================================

(* synthesize *)
module mkL1Cache_Synth(L1Cache#(L1_LINE_SIZE, L1_NUM_SETS, L1_NUM_WAYS));
    if(valueOf(L1_TILES) < valueOf(L1_NUM_WAYS)*valueOf(L1_LINE_SIZE)
       || valueOf(L1_TILES) != valueOf(L1_NUM_SETS)*valueOf(L1_NUM_WAYS)*valueOf(L1_LINE_SIZE))
        errorM("L1 tiles must be a positive multiple of ways * line size");
    let c <- mkL1Cache;
    return c;
endmodule

endpackage
