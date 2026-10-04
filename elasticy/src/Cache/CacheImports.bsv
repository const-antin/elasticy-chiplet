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
typedef 1  L1_NUM_WAYS;    // direct-mapped
typedef 8  L2_LINE_SIZE;   // tiles per L2 cache line (matches L1)
typedef 2  L2_NUM_WAYS;    // 2-way set-associative

// Physical L2 ports; PMUs are multiplexed onto these. Must divide
// L2MUX_NUM_PMU exactly (see PMUS_PER_PORT below).
typedef 4  L2_NUM_PORTS;

`ifdef CACHE_CFG_128L1
typedef 128  L1_NUM_SETS;
typedef 5760 L2_NUM_SETS_CFG;
`elsif CACHE_CFG_256L1
typedef 256  L1_NUM_SETS;
typedef 5376 L2_NUM_SETS_CFG;
`elsif CACHE_CFG_512L1
typedef 512  L1_NUM_SETS;
typedef 4608 L2_NUM_SETS_CFG;
`elsif CACHE_CFG_1024L1
typedef 1024 L1_NUM_SETS;
typedef 3072 L2_NUM_SETS_CFG;
`elsif CACHE_CFG_1536L1
typedef 1536 L1_NUM_SETS;
typedef 1536 L2_NUM_SETS_CFG;
`else
// Default: the 64-set L1 geometry the frozen ASPLOS snapshot was built with.
typedef 64   L1_NUM_SETS;
typedef 2304 L2_NUM_SETS_CFG;
`endif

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

// Off-chip translation retains this many tile-address bits per stream.
// Passthrough reuses this address window after response retirement.
typedef TExp#(TAdd#(OC_VPN_PAGE_BITS, TLog#(OC_PAGE_SIZE))) CACHE_ADDRESSABLE_TILES;

// ================================================================
// Synthesized L1 Cache
// ================================================================

(* synthesize *)
module mkL1Cache_Synth(L1Cache#(L1_LINE_SIZE, L1_NUM_SETS, L1_NUM_WAYS));
    let c <- mkL1Cache;
    return c;
endmodule

// ================================================================
// Synthesized L2 Cache
// ================================================================

(* synthesize *)
module mkL2Cache_Synth(L2Cache#(L2_LINE_SIZE, L1_LINE_SIZE, L2_NUM_SETS, L2_NUM_WAYS, L2_NUM_PORTS));
`ifdef L2_BYPASS
    let c <- mkL2CacheBypass;
`else
    let c <- mkL2Cache;
`endif
    return c;
endmodule

// ================================================================
// Synthesized Off-Chip Memory
// ================================================================

(* synthesize *)
module mkOffChipMemory_Synth(OffChipMemory#(OC_PHYS_PAGES, OC_PAGE_SIZE, OC_TLB_SIZE, OC_MAX_VIRT_PAGES));
    let m <- mkOffChipMemory;
    return m;
endmodule

// ================================================================
// L2 Port Mux + L2 + OffChipMemory — synthesis boundary
//
// Wraps L2 cache, off-chip memory, and the PMU-to-L2 port
// multiplexer behind a single synthesis boundary so the top-level
// system module doesn't inherit ~80 extra rules.
// ================================================================

typedef TMul#(NUM_PMUS_X, NUM_PMUS_Y) L2MUX_NUM_PMU;
typedef TDiv#(L2MUX_NUM_PMU, L2_NUM_PORTS) PMUS_PER_PORT;

interface L2Subsystem;
    interface Vector#(L2MUX_NUM_PMU, Server#(CacheLineReq#(L1_LINE_SIZE),
                                              CacheLineResp#(L1_LINE_SIZE))) pmu_ports;
    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    method Action displayStats();
endinterface

(* synthesize *)
module mkL2Subsystem(L2Subsystem);
    Integer n_pmu = valueOf(L2MUX_NUM_PMU);
    Integer n_l2p = valueOf(L2_NUM_PORTS);

    let l2_cache <- mkL2Cache_Synth;
    let offchip_mem <- mkOffChipMemory_Synth;
    mkConnection(l2_cache.toOffChip_Data, offchip_mem.axi_data);
    mkConnection(l2_cache.toOffChip_Meta, offchip_mem.axi_meta);

    Vector#(L2MUX_NUM_PMU, FIFOF#(CacheLineReq#(L1_LINE_SIZE)))  req_bufs  <- replicateM(mkFIFOF);
    Vector#(L2MUX_NUM_PMU, FIFOF#(CacheLineResp#(L1_LINE_SIZE))) resp_bufs <- replicateM(mkFIFOF);

    Vector#(L2_NUM_PORTS, Reg#(Maybe#(UInt#(TLog#(L2MUX_NUM_PMU))))) resp_route <- replicateM(mkReg(tagged Invalid));

    Integer pmus_per_port = valueOf(PMUS_PER_PORT);

    // Round-robin pointer per port (slot index 0..PMUS_PER_PORT-1)
    Vector#(L2_NUM_PORTS, Reg#(UInt#(TLog#(PMUS_PER_PORT)))) rr_lp_vec <- replicateM(mkReg(0));

    // Per-port grant: which slot won arbitration. ConfigReg avoids
    // read/write scheduling conflict between arbiter and forwarders.
    Vector#(L2_NUM_PORTS, Reg#(Maybe#(UInt#(TLog#(PMUS_PER_PORT))))) l2_grant
        <- replicateM(mkConfigReg(tagged Invalid));

    // Central arbiter — fires every cycle, no FIFO side-effects.
    // Reads req_bufs[].notEmpty (explicit, no implicit condition),
    // writes grant registers and round-robin pointers.
    (* no_implicit_conditions, fire_when_enabled *)
    rule l2_arb;
        for (Integer lp = 0; lp < n_l2p; lp = lp + 1) begin
            Maybe#(UInt#(TLog#(PMUS_PER_PORT))) winner = tagged Invalid;
            if (!isValid(resp_route[lp])) begin
                for (Integer k = 0; k < pmus_per_port; k = k + 1)
                    if (!isValid(winner)
                            && fromInteger(k) >= rr_lp_vec[lp]
                            && req_bufs[k * n_l2p + lp].notEmpty)
                        winner = tagged Valid fromInteger(k);
                if (!isValid(winner))
                    for (Integer k = 0; k < pmus_per_port; k = k + 1)
                        if (!isValid(winner)
                                && fromInteger(k) < rr_lp_vec[lp]
                                && req_bufs[k * n_l2p + lp].notEmpty)
                            winner = tagged Valid fromInteger(k);
            end
            l2_grant[lp] <= winner;
            if (winner matches tagged Valid .w)
                rr_lp_vec[lp] <= (w + 1) % fromInteger(pmus_per_port);
        end
    endrule

    // Per-port: mutually-exclusive forwarder rules + response routing
    for (Integer lp = 0; lp < n_l2p; lp = lp + 1) begin
        Rules fwd_rules = emptyRules;
        for (Integer k = 0; k < pmus_per_port; k = k + 1) begin
            Integer pmu_idx = k * n_l2p + lp;
            fwd_rules = rJoinMutuallyExclusive(fwd_rules,
                rules
                    rule l2_fwd if (l2_grant[lp] matches tagged Valid .w
                                    &&& w == fromInteger(k)
                                    &&& !isValid(resp_route[lp]));
                        let r = req_bufs[pmu_idx].first;
                        req_bufs[pmu_idx].deq;
                        l2_cache.fromL1[lp].request.put(r);
                        resp_route[lp] <= tagged Valid fromInteger(pmu_idx);
                    endrule
                endrules);
        end
        addRules(fwd_rules);

        rule l2_route_resp if (resp_route[lp] matches tagged Valid .dst);
            let resp <- l2_cache.fromL1[lp].response.get();
            resp_bufs[dst].enq(resp);
            resp_route[lp] <= tagged Invalid;
        endrule
    end

    Vector#(L2MUX_NUM_PMU, Server#(CacheLineReq#(L1_LINE_SIZE),
                                    CacheLineResp#(L1_LINE_SIZE))) port_vec = newVector;
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        port_vec[i] = interface Server;
            interface Put request;
                method Action put(CacheLineReq#(L1_LINE_SIZE) r);
                    req_bufs[i].enq(r);
                endmethod
            endinterface
            interface Get response;
                method ActionValue#(CacheLineResp#(L1_LINE_SIZE)) get();
                    let v = resp_bufs[i].first;
                    resp_bufs[i].deq;
                    return v;
                endmethod
            endinterface
        endinterface;
    end

    interface pmu_ports = port_vec;
    method Bool offchip_read_credit_wanted()  = l2_cache.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = l2_cache.offchip_write_credit_wanted();
    method Action offchip_read_credit_grant(Bool g);
        l2_cache.offchip_read_credit_grant(g);
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        l2_cache.offchip_write_credit_grant(g);
    endmethod
    method Action displayStats();
        l2_cache.displayStats();
        offchip_mem.displayStats();
    endmethod
endmodule

endpackage
