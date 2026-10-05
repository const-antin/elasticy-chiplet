package CacheSubsystems;
import CacheImports::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import CacheTypes::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import Semi_FIFOF::*;
import AXI4_Types::*;
// BSV preprocessing is local to each package. Defaults in CacheImports do
// not reach this synthesis package; command-line overrides apply to both.
`ifndef CACHE_L2_BANKS
`define CACHE_L2_BANKS 4
`endif
`ifndef CACHE_L2_MSHRS
`define CACHE_L2_MSHRS 8
`endif
`ifndef CACHE_L2_WRITEBACKS
`define CACHE_L2_WRITEBACKS 4
`endif
// ================================================================
// Synthesized L2 Cache
// ================================================================

(* synthesize *)
module mkL2Cache_Synth(L2Cache#(L2_LINE_SIZE, L1_LINE_SIZE, L2_NUM_SETS, L2_NUM_WAYS, L2_NUM_PORTS));
`ifdef L2_BYPASS
    let c <- mkL2CacheBypass;
`else
    if(valueOf(L2_TILES) != valueOf(L2_NUM_SETS)*valueOf(L2_NUM_WAYS)*valueOf(L2_LINE_SIZE))
        errorM("L2 tiles must be divisible by ways * line size");
    Bit#(`CACHE_L2_BANKS) bankConfig=0;
    Bit#(`CACHE_L2_MSHRS) missConfig=0;
    let c <- mkBankedL2Cache(bankConfig, missConfig, `CACHE_L2_WRITEBACKS);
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

// The L2's port count is a property of the CHIP, not of whatever slice of it
// this build happens to contain. Deriving it from NUM_PMUS_X/Y is right for a
// whole-chip build, where they describe the chip, and wrong for a DAM node,
// where they describe one node: a 2x2 interior node would size the mux for 4
// PMUs against L2_NUM_PORTS = 4, leaving PMUS_PER_PORT = 1 and an arbiter that
// indexes off the end of its own round-robin vector.
//
// That bites even in a node that never instantiates the L2, because
// mkL2Subsystem is a (* synthesize *) boundary and bsc elaborates it whether or
// not anything uses it. build_node.py supplies the chip-wide count from the
// design; a whole-chip build keeps deriving it locally, which is the same
// number there.
`ifdef CACHE_CHIP_NUM_PMU
typedef `CACHE_CHIP_NUM_PMU L2MUX_NUM_PMU;
`else
typedef TMul#(NUM_PMUS_X, NUM_PMUS_Y) L2MUX_NUM_PMU;
`endif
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

    // The mux maps PMU port p to L2 port p % L2_NUM_PORTS, slot p /
    // L2_NUM_PORTS, and the arbiter below walks slots x ports. That covers
    // every PMU exactly once only when the ports divide the PMU count. If they
    // do not, the walk either misses PMUs at the end -- which starve in
    // silence -- or indexes past the vector, which fails as an opaque static
    // index error rather than as a sentence. Nothing here is tied to 36 or 48
    // PMUs; CACHE_CHIP_NUM_PMU comes from the design. This is the one real
    // constraint on that number, so it says so.
    if (n_pmu % n_l2p != 0)
        error("L2_NUM_PORTS (" + integerToString(n_l2p) + ") must divide "
              + "CACHE_CHIP_NUM_PMU (" + integerToString(n_pmu) + ") exactly; "
              + "it is nodes times the largest per-node PMU count, so either "
              + "change L2_NUM_PORTS or pad the design's PMU count");

    let l2_cache <- mkL2Cache_Synth;
    let offchip_mem <- mkOffChipMemory_Synth;
    mkConnection(l2_cache.toOffChip_Data, offchip_mem.axi_data);
    mkConnection(l2_cache.toOffChip_Meta, offchip_mem.axi_meta);

    Vector#(L2MUX_NUM_PMU, FIFOF#(CacheLineReq#(L1_LINE_SIZE)))  req_bufs  <- replicateM(mkFIFOF);
    Vector#(L2MUX_NUM_PMU, FIFOF#(CacheLineResp#(L1_LINE_SIZE))) resp_bufs <- replicateM(mkFIFOF);

    // Remap the eight upstream transaction slots per ingress port. Responses
    // may arrive out of order from different banks; restore both source and
    // original L1 transaction identity before returning them.
    Vector#(L2_NUM_PORTS, Vector#(CACHE_MAX_OUTSTANDING, Reg#(Maybe#(UInt#(TLog#(L2MUX_NUM_PMU)))))) resp_route <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(L2_NUM_PORTS, Vector#(CACHE_MAX_OUTSTANDING, Reg#(CacheTxnId))) original_txn <- replicateM(replicateM(mkRegU));
    Vector#(L2_NUM_PORTS, Reg#(UInt#(TLog#(CACHE_MAX_OUTSTANDING)))) grant_slot <- replicateM(mkConfigReg(0));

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
            Maybe#(UInt#(TLog#(CACHE_MAX_OUTSTANDING))) freeSlot=tagged Invalid;
            for(Integer t=0;t<valueOf(CACHE_MAX_OUTSTANDING);t=t+1)
                if(!isValid(freeSlot) && !isValid(resp_route[lp][t])) freeSlot=tagged Valid fromInteger(t);
            grant_slot[lp] <= fromMaybe(0,freeSlot);
            if (isValid(freeSlot)) begin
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
            if (winner matches tagged Valid .w) begin
                UInt#(TAdd#(TLog#(PMUS_PER_PORT),1)) nextSlot=zeroExtend(w)+1;
                rr_lp_vec[lp] <= nextSlot>=fromInteger(pmus_per_port) ? 0 : truncate(nextSlot);
            end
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
                                    &&& !isValid(resp_route[lp][grant_slot[lp]]));
                        let r = req_bufs[pmu_idx].first;
                        req_bufs[pmu_idx].deq;
                        let slot=grant_slot[lp];
                        original_txn[lp][slot] <= r.txn;
                        r.txn=cacheTxn(r.reqType==CacheReq_Write,slot);
                        l2_cache.fromL1[lp].request.put(r);
                        resp_route[lp][slot] <= tagged Valid fromInteger(pmu_idx);
                    endrule
                endrules);
        end
        addRules(fwd_rules);

        Vector#(PMUS_PER_PORT,FIFOF#(CacheLineResp#(L1_LINE_SIZE))) local_resp=newVector;
        for(Integer k=0;k<pmus_per_port;k=k+1) local_resp[k]=resp_bufs[k*n_l2p+lp];
        rule l2_route_resp;
            let resp <- l2_cache.fromL1[lp].response.get();
            let slot=resp.txn.slot;
            if(resp_route[lp][slot] matches tagged Valid .dst) begin
                resp.txn=original_txn[lp][slot];
                local_resp[dst/fromInteger(n_l2p)].enq(resp);
                resp_route[lp][slot] <= tagged Invalid;
            end else begin
                $display("ERROR: L2 returned unallocated routing slot"); $finish(1);
            end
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
