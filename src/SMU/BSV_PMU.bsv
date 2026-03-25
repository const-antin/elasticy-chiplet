package BSV_PMU;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import Connectable::*;
import CommitIfc::*;
import RegFile::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUFreeList::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_PMU_L1
`define PMU_L1(args) $display args
`else
`define PMU_L1(args) if (False) $display args
`endif
`ifdef DEBUG_PMU_L2
`define PMU_L2(args) $display args
`else
`define PMU_L2(args) if (False) $display args
`endif

interface BSV_PMU_IFC;
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  in_req_data;

    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;

    method ActionValue#(PMUSavedState) reconfigure(Maybe#(StopToken) new_rank);
    method Action restore(PMUSavedState state);
    method Action set_default();
    method Action set_rank(StopToken r);
    method Bool is_active();
    method Action print_stats();
endinterface

typedef 4 FIFO_CAP;

typedef TMul#(OFFCHIP_SETS, OFFCHIP_FRPS) OC_TOTAL_ENTRIES;
typedef TLog#(OC_TOTAL_ENTRIES) OC_ADDR_W;

typedef TMul#(SETS, FRAMES_PER_SET) ON_TOTAL_ENTRIES;
typedef TLog#(ON_TOTAL_ENTRIES) ON_ADDR_W;

function PMUFrameId frpsMaxIdx(LocKind k);
    return (k == LOC_OFFCHIP) ? fromInteger(valueOf(OFFCHIP_FRPS) - 1)
                              : fromInteger(valueOf(FRAMES_PER_SET) - 1);
endfunction

function Bit#(OC_ADDR_W) ocAddr(PMUSetId s, PMUFrameId idx);
    UInt#(OC_ADDR_W) addr = extend(s) * fromInteger(valueOf(OFFCHIP_FRPS)) + extend(idx);
    return pack(addr);
endfunction

function Bit#(ON_ADDR_W) onAddr(PMUSetId s, PMUFrameId idx);
    UInt#(ON_ADDR_W) addr = extend(s) * fromInteger(valueOf(FRAMES_PER_SET)) + extend(idx);
    return pack(addr);
endfunction

module mkBSV_PMU#(PMUCoord px, PMUCoord py, Vector#(NUM_DIRS, Bool) neighbors, Bit#(4) stage_position)(BSV_PMU_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    Reg#(Maybe#(PMUStorageLoc)) rg_last_written         <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUReadReq))    rg_next_to_dequeue      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_pending_load    <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_neighbor_load   <- mkConfigReg(tagged Invalid);
    Reg#(Bit#(TLog#(NUM_DIRS))) rg_neighbor_load_dir    <- mkConfigReg(0);
    Reg#(Maybe#(PMUStorageLoc)) rg_oc_nbr_loc           <- mkConfigReg(tagged Invalid);
    Reg#(PMUCoord)              rg_oc_nbr_ox            <- mkConfigReg(0);
    Reg#(PMUCoord)              rg_oc_nbr_oy            <- mkConfigReg(0);
    Reg#(UInt#(32))             rg_oc_nbr_epoch         <- mkConfigReg(0);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_free            <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_head                 <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_space_req_in_flight  <- mkConfigReg(False);
    Reg#(Bool)                  rg_pending_ack_data[2]  <- mkCReg(2, False);

    Reg#(StopToken) rg_rank  <- mkConfigReg(1);
    Reg#(UInt#(32)) rg_epoch <- mkConfigReg(0);

    // On-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(ON_ADDR_W), PMUTaggedTile) mem_data <- mkRegFileFull;
    RegFile#(Bit#(ON_ADDR_W), NextKind)      mem_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(SETS)), PMUStorageLoc) mem_np <- mkRegFileFull;
    PMUFreeList#(SETS) freelist <- mkPMUOnChipFreeList;

    // Off-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(OC_ADDR_W), PMUTaggedTile) oc_data <- mkRegFileFull;
    RegFile#(Bit#(OC_ADDR_W), NextKind)      oc_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), PMUStorageLoc) oc_np <- mkRegFileFull;
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUOffChipFreeList;

    PulseWire w_restoring    <- mkPulseWire;
    PulseWire w_reconfiguring <- mkPulseWire;

    Reg#(Bool)          oc_read_active   <- mkConfigReg(False);
    Reg#(UInt#(8))      oc_read_lat_rem  <- mkReg(0);
    Reg#(UInt#(32))     oc_read_epoch    <- mkReg(0);

    FIFOF#(LoadBufEntryBits) load_buf <- mkSizedFIFOF(fromInteger(valueOf(FRAMES_PER_SET)));

    FIFOF#(LinkUpdBits) link_upd_fifo <- mkSizedFIFOF(8);

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_in_req_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_in_rsp_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_in_dealloc    <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_in_upd        <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_in_req_data   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_out_req_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_out_rsp_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_out_dealloc   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_out_upd       <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_out_req_data  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    FIFOF#(PMUNocBits) noc_in_fifo  <- mkSizedFIFOF(valueOf(FIFO_CAP));
    FIFOF#(PMUNocBits) noc_out_fifo <- mkSizedFIFOF(valueOf(FIFO_CAP));

    FIFOF#(PMUDeallocMsg) fifo_pending_remote_dealloc <- mkFIFOF;
    FIFOF#(PMUDeallocMsg) fifo_ack_remote_dealloc    <- mkFIFOF;

    FIFOF#(Tuple2#(LocKind, PMUSetId))      fifo_pending_ack_dealloc  <- mkSizedFIFOF(16);

    // ================================================================
    // Performance counters
    // ================================================================
    // Tile-level counters (each written by exactly one rule to avoid conflicts)
    Reg#(UInt#(32)) cnt_tiles_stored_onchip    <- mkReg(0);  // phase7_store: local on-chip
    Reg#(UInt#(32)) cnt_tiles_sent_neighbor     <- mkReg(0);  // phase7_store: forwarded to neighbor
    Reg#(UInt#(32)) cnt_tiles_recv_neighbor     <- mkReg(0);  // phase5_noc_receive: stored on behalf of neighbor
    Reg#(UInt#(32)) cnt_tiles_loaded      <- mkReg(0);

    // Line-level (set-level) counters — this is the primary traffic metric
    Reg#(UInt#(32)) cnt_lines_written     <- mkReg(0);
    Reg#(UInt#(32)) cnt_lines_read        <- mkReg(0);
    Reg#(UInt#(32)) cnt_local_lines_written   <- mkReg(0);
    Reg#(UInt#(32)) cnt_local_lines_read      <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_lines_written <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_lines_read    <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_tiles_written <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_tiles_read    <- mkReg(0);
    Reg#(UInt#(32)) cnt_neighbor_lines_written <- mkReg(0);
    Reg#(UInt#(32)) cnt_neighbor_lines_read    <- mkReg(0);

    // Set allocation/free counters
    Reg#(UInt#(32)) cnt_sets_allocated    <- mkReg(0);
    Reg#(UInt#(32)) cnt_sets_freed        <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_allocated <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_freed     <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_freed_repoll <- mkReg(0);

    Reg#(UInt#(32)) cnt_tokens_in         <- mkReg(0);
    Reg#(UInt#(32)) cnt_tokens_out        <- mkReg(0);
    Reg#(UInt#(32)) cnt_data_out          <- mkReg(0);
    Reg#(UInt#(32)) cnt_total_cycles      <- mkReg(0);
    Reg#(UInt#(32)) cnt_peak_onchip_sets  <- mkReg(0);
    Reg#(UInt#(32)) cnt_peak_offchip_sets <- mkReg(0);

    rule count_cycles;
        cnt_total_cycles <= cnt_total_cycles + 1;
        UInt#(32) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(32) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (onchip_in_use > cnt_peak_onchip_sets)
            cnt_peak_onchip_sets <= onchip_in_use;
        if (offchip_in_use > cnt_peak_offchip_sets)
            cnt_peak_offchip_sets <= offchip_in_use;
        if (pack(cnt_total_cycles)[6:0] == 0)
            $display("PMU_SNAP[%0d,%0d] cc=%0d onchip=%0d/%0d oc_tiles_w=%0d oc_tiles_r=%0d",
                     px, py, cnt_total_cycles, onchip_in_use, valueOf(SETS),
                     cnt_offchip_tiles_written, cnt_offchip_tiles_read);
    endrule

`ifdef DEBUG_PMU_L2
    rule display_any_fifo_full;
    // Print if any FIFO is full (for all FIFOs defined above)
    if (!load_buf.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: load_buf", $time, px, py);

    if (!link_upd_fifo.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: link_upd_fifo", $time, px, py);

    for (Integer dir = 0; dir < valueOf(NUM_DIRS); dir = dir + 1) begin
        if (!fifo_in_req_space[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_in_req_space[%0d]", $time, px, py, dir);
        if (!fifo_in_rsp_space[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_in_rsp_space[%0d]", $time, px, py, dir);
        if (!fifo_in_dealloc[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_in_dealloc[%0d]", $time, px, py, dir);
        if (!fifo_in_upd[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_in_upd[%0d]", $time, px, py, dir);
        if (!fifo_in_req_data[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_in_req_data[%0d]", $time, px, py, dir);

        if (!fifo_out_req_space[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_out_req_space[%0d]", $time, px, py, dir);
        if (!fifo_out_rsp_space[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_out_rsp_space[%0d]", $time, px, py, dir);
        if (!fifo_out_dealloc[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_out_dealloc[%0d]", $time, px, py, dir);
        if (!fifo_out_upd[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_out_upd[%0d]", $time, px, py, dir);
        if (!fifo_out_req_data[dir].notFull) 
            $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_out_req_data[%0d]", $time, px, py, dir);
    end

    if (!noc_in_fifo.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: noc_in_fifo", $time, px, py);
    if (!noc_out_fifo.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: noc_out_fifo", $time, px, py);

    if (!fifo_pending_remote_dealloc.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_pending_remote_dealloc", $time, px, py);
    if (!fifo_ack_remote_dealloc.notFull) 
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_ack_remote_dealloc", $time, px, py);

    if (!fifo_pending_ack_dealloc.notFull)
        $display("[%0t] PMU[%0d,%0d] FIFO FULL: fifo_pending_ack_dealloc", $time, px, py);


    endrule 

    rule display_regs;
        $display("[%0t] PMU[%0d,%0d] REG: rg_next_to_dequeue = %s, rg_next_pending_load = %s", 
                $time, px, py, fshow(rg_next_to_dequeue), fshow(rg_next_pending_load));
    endrule 
`endif

    Reg#(UInt#(8)) rg_space_resps_pending     <- mkReg(0);
    Reg#(Bool)     rg_got_space_yes           <- mkConfigReg(False);
    Reg#(Maybe#(Bit#(2))) rg_space_found_dir  <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_repoll_timer            <- mkConfigReg(0);

    Wire#(Maybe#(ChannelMessage)) w_data_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_data_in_accept <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) w_token_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_token_in_accept <- mkDWire(False);

    function Bool isBusyStoring();
        Bool data_pending = isValid(w_data_in_msg);
        Bool partial = False;
        if (rg_next_free matches tagged Valid .nf &&& nf.idx != 0)
            partial = True;
        return data_pending || partial;
    endfunction

    // ================================================================
    // Apply link updates
    // ================================================================
    rule apply_link_update (link_upd_fifo.notEmpty);
        LinkUpd u = unpack(link_upd_fifo.first);
        link_upd_fifo.deq;
        `PMU_L2(("[%0t] PMU[%0d,%0d] APPLY_LINK_UPDATE: NEXT_SET: prev=%0d next=%0d", $time, px, py, u.prev.set, u.next_loc.set));
        if (u.prev.kind == LOC_OFFCHIP) begin
            oc_nk.upd(ocAddr(u.prev.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET)
                oc_np.upd(truncate(pack(u.prev.set)), u.next_loc);
        end else begin
            mem_nk.upd(onAddr(u.prev.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET) begin 
                mem_np.upd(truncate(pack(u.prev.set)), u.next_loc);
            end 
        end
    endrule

    // If we allocated off-chip but local on-chip space is now available
    // (e.g. a set was freed by dealloc), swap back to on-chip.
    (* preempts = "phase7_store, phase6b_prefer_onchip" *)
    rule phase6b_prefer_onchip (rg_next_free matches tagged Valid .nf
                                &&& nf.kind == LOC_OFFCHIP
                                &&& nf.idx == 0
                                &&& !freelist.is_empty());
        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP->ONCHIP: returning unused offchip set=%0d",
                 $time, px, py, nf.set));
        oc_freelist.free_safe(nf.set);
        rg_next_free <= tagged Invalid;
        rg_space_found_dir <= tagged Invalid;
    endrule

    // ================================================================
    // Store tile
    // ================================================================
    rule phase7_store (w_data_in_msg matches tagged Valid .cm
                       &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                       &&& inner_data matches tagged Tag_Tile .tile_data
                       &&& isValid(rg_next_free)
                       &&& !w_reconfiguring &&& !w_restoring);
        PMUStorageLoc loc = fromMaybe(?, rg_next_free);
        PMUTaggedTile tt = PMUTaggedTile { t: tile_data, st: st_val };
        StopEval se = processStopToken(st_val, rg_rank);
        tt.st = se.new_st;

        Bool token_blocked = se.emit && isValid(rg_pending_token_out[0]);

        // Check if cross-PMU upd FIFO is needed and available
        Bool need_remote_upd = False;
        Bool remote_upd_ok = True;
        Bool need_local_link = False;
        if (rg_last_written matches tagged Valid .pv &&& !locEq(pv, loc)) begin
            Bool same_set = pv.set == loc.set && pv.kind == loc.kind
                            && pv.x == loc.x && pv.y == loc.y;
            if (!same_set && !locIsLocal(pv, px, py)) begin
                need_remote_upd = True;
                let udir = routingDirection(px, py, pv.x, pv.y);
                if (udir matches tagged Valid .udd)
                    remote_upd_ok = fifo_out_upd[pack(udd)].notFull;
                else
                    remote_upd_ok = False;
            end else if (locIsLocal(pv, px, py))
                need_local_link = True;
        end

        Bool link_blocked = need_local_link && !link_upd_fifo.notFull;
        
        Bool updated_mem = False;

        if (!token_blocked && !link_blocked && locIsLocal(loc, px, py)) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] STORE %s: set=%0d idx=%0d tile=%h st=%0d emit=%0d",
                     $time, px, py, loc.kind == LOC_ONCHIP ? "onchip" : "offchip", loc.set, loc.idx, tt.t, st_val, se.emit));
            if (loc.kind == LOC_ONCHIP) begin
                mem_data.upd(onAddr(loc.set, loc.idx), tt);
                mem_nk.upd(onAddr(loc.set, loc.idx), NEXT_NONE);
                cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
            end else begin
                oc_data.upd(ocAddr(loc.set, loc.idx), tt);
                oc_nk.upd(ocAddr(loc.set, loc.idx), NEXT_NONE);
                cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;
                if (loc.idx == 0)
                    $display("PMU_OC_STORE[%0d,%0d] t=%0t set=%0d", px, py, $time, loc.set);
            end
            updated_mem = True;

        end else if (!token_blocked && !link_blocked && !locIsLocal(loc, px, py)
                     && noc_out_fifo.notFull && remote_upd_ok) begin
            `PMU_L2(("[%0t] PMU[%0d,%0d] SENDING TO NEIGHBOR: (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d",
                     $time, px, py, loc.x, loc.y, loc.set, loc.idx, tt.t, st_val));
            noc_out_fifo.enq(pack(msgStore(px, py, loc, tt, tagged Invalid, loc.x, loc.y, se.emit)));
            cnt_tiles_sent_neighbor <= cnt_tiles_sent_neighbor + 1;
            updated_mem = True;
        end

        if (rg_last_written matches tagged Valid .pv &&& updated_mem &&& !locEq(pv, loc)) begin
            Bool same_set = pv.set == loc.set && pv.kind == loc.kind
                            && pv.x == loc.x && pv.y == loc.y;
            if (same_set && locIsLocal(loc, px, py)) begin
                link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_FRAME }));
            end else if (!same_set && locIsLocal(pv, px, py)) begin
                link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_SET }));
            end else if (!same_set) begin
                let udir = routingDirection(px, py, pv.x, pv.y);
                if (udir matches tagged Valid .udd)
                    fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, pv, loc, pv.x, pv.y)));
            end
        end
        if (updated_mem) begin
            w_data_in_accept <= True;

            PMUStorageLoc cur_head = isValid(rg_head) ? fromMaybe(?, rg_head) : loc;
            Bool had_head = isValid(rg_head);

            PMUFrameId max_idx = frpsMaxIdx(loc.kind);
            if (se.emit) begin
                `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_OUT: head kind=%0d set=%0d idx=%0d st=%0d",
                         $time, px, py, cur_head.kind, cur_head.set, cur_head.idx, se.new_st));
                rg_pending_token_out[0] <= tagged Valid TokenOut { head: cur_head, st: se.new_st };
                cnt_tokens_out <= cnt_tokens_out + 1;
                // Last frame in the chain is finalized
                cnt_lines_written <= cnt_lines_written + 1;
                if (loc.kind == LOC_ONCHIP && locIsLocal(loc, px, py))
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else if (loc.kind == LOC_OFFCHIP)
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                else
                    cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_next_free <= tagged Invalid;
            end else begin
                if (!had_head)
                    rg_head <= tagged Valid loc;
                rg_last_written <= tagged Valid loc;
                if (loc.idx >= max_idx) begin
                    rg_next_free <= tagged Invalid;
                    // Current frame is full, new set will be allocated
                    cnt_lines_written <= cnt_lines_written + 1;
                    if (loc.kind == LOC_ONCHIP && locIsLocal(loc, px, py))
                        cnt_local_lines_written <= cnt_local_lines_written + 1;
                    else if (loc.kind == LOC_OFFCHIP)
                        cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                    else
                        cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
                end else
                    rg_next_free <= tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            end
        end
    endrule

    // ================================================================
    // Issue local load
    // ================================================================

    Wire#(Bool) start_offchip_latency <- mkDWire(False);
    rule phase8_issue_load (isValid(rg_next_pending_load)
                            &&& load_buf.notFull &&& !w_reconfiguring &&& !oc_read_active &&& configured == CONFIGURED);

        `PMU_L2(("[%0t] PMU[%0d,%0d] ISSUE LOAD", $time, px, py));
        PMUStorageLoc loc = fromMaybe(?, rg_next_pending_load);

        if (locIsLocal(loc, px, py) && loc.kind == LOC_ONCHIP) begin
            NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
            if (nk_val != NEXT_PENDING) begin
                PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                `PMU_L1(("[%0t] PMU[%0d,%0d] LOAD: kind=%0d set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                         $time, px, py, loc.kind, loc.set, loc.idx, tt.t, tt.st, nk_val));
                cnt_tiles_loaded <= cnt_tiles_loaded + 1;
                Maybe#(PMUStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
                else if (nk_val == NEXT_SET)
                    nxt = tagged Valid mem_np.sub(truncate(pack(loc.set)));

                if (nk_val == NEXT_NONE)
                    tt.st = rg_rank + rg_next_to_dequeue.Valid.st;
                else
                    `PMU_L2(("[%0t] PMU[%0d,%0d] ELSE-CASE LOAD: set=%0d idx=%0d tile=%h st=%0d nk=%0d, nxt=%s",
                             $time, px, py, loc.set, loc.idx, tt.t, tt.st, nk_val, fshow(nxt)));
                LoadBufEntry entry = LoadBufEntry {
                    data: tt, loc: loc, next: nxt,
                    epoch: rg_epoch,
                    dealloc: rg_next_to_dequeue.Valid.dealloc
                };
                load_buf.enq(pack(entry));

                if (nxt matches tagged Valid .nloc
                    &&& nloc.set == loc.set
                    &&& nloc.kind == loc.kind
                    &&& nloc.x == loc.x
                    &&& nloc.y == loc.y) begin 
                    rg_next_pending_load <= nxt;
                end else begin 
                    rg_next_pending_load <= tagged Invalid;
                    cnt_local_lines_read <= cnt_local_lines_read + 1;
                    cnt_lines_read <= cnt_lines_read + 1;
                end 
            end
        end else if (locIsLocal(loc, px, py) && loc.kind == LOC_OFFCHIP) begin
            if (!oc_read_active) begin
                oc_read_active <= True;
                start_offchip_latency <= True;
            end
        end else begin
            let dir = routingDirection(px, py, loc.x, loc.y);
            if (dir matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] ENQING REQ_LOAD: ", $time, px, py, fshow(loc)));
                    fifo_out_req_data[pack(dd)].enq(pack(
                        msgReqLoad(px, py, loc, rg_epoch, loc.x, loc.y)));
                    rg_next_pending_load <= tagged Invalid;
                end
            end
        end
    endrule

    rule handle_ofc_latency (start_offchip_latency || oc_read_lat_rem > 0);
        if (start_offchip_latency) begin
            oc_read_lat_rem <= fromInteger(valueOf(OFFCHIP_LATENCY));
        end else if (oc_read_lat_rem > 0) begin
            oc_read_lat_rem <= oc_read_lat_rem - 1;
        end
    endrule 

    // ================================================================
    // Accept token
    // ================================================================
    rule phase8_accept_token (!isValid(rg_next_to_dequeue)
                              &&& w_token_in_msg matches tagged Valid .cm
                              &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                              &&& inner_data matches tagged Tag_Ref {.addr, .dealloc});
        PMUStorageLoc head_loc = unpack(truncate(addr));
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_IN: head kind=%0d set=%0d idx=%0d st=%0d dealloc=%0d",
                 $time, px, py, head_loc.kind, head_loc.set, head_loc.idx, st_val, dealloc));
        rg_next_pending_load <= tagged Valid head_loc;
        rg_next_to_dequeue <= tagged Valid PMUReadReq { kind: head_loc.kind, x: head_loc.x, y: head_loc.y, set: head_loc.set, idx: head_loc.idx, dealloc: dealloc, st: st_val };
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    // ================================================================
    // Off-chip read pipeline
    // ================================================================
    (* preempts = "(phase9_offchip_local, phase9_offchip_neighbor), phase8_issue_load" *)
    rule phase9_offchip_local (oc_read_active &&& oc_read_lat_rem == 0
                               &&& rg_next_pending_load matches tagged Valid .loc
                               &&& !isValid(rg_oc_nbr_loc));
        PMUTaggedTile tt = oc_data.sub(ocAddr(loc.set, loc.idx));
        NextKind nk_val  = oc_nk.sub(ocAddr(loc.set, loc.idx));
        Maybe#(PMUStorageLoc) nxt = tagged Invalid;
        Bool done_with_set = True;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            done_with_set = False;
        end else if (nk_val == NEXT_SET) begin
            nxt = tagged Valid oc_np.sub(truncate(pack(loc.set)));
        end

        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP READ: epoch=%0d set=%0d idx=%0d nk=%0d",
                 $time, px, py, rg_epoch, loc.set, loc.idx, nk_val));
        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
        if (nk_val == NEXT_NONE)
            tt.st = rg_rank + rg_next_to_dequeue.Valid.st;
        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            epoch: rg_epoch,
            dealloc: rg_next_to_dequeue.Valid.dealloc
        };
        load_buf.enq(pack(entry));
        if (done_with_set) begin
            oc_read_active <= False;
            rg_next_pending_load <= tagged Invalid;
            cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
            cnt_lines_read <= cnt_lines_read + 1;
        end else
            rg_next_pending_load <= nxt;
    endrule

    rule phase9_offchip_neighbor (oc_read_active &&& oc_read_lat_rem == 0
                                  &&& rg_oc_nbr_loc matches tagged Valid .loc);
        PMUTaggedTile tt = oc_data.sub(ocAddr(loc.set, loc.idx));
        NextKind nk_val  = oc_nk.sub(ocAddr(loc.set, loc.idx));
        Maybe#(PMUStorageLoc) nxt = tagged Invalid;
        Bool done_with_set = True;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            done_with_set = False;
        end else if (nk_val == NEXT_SET) begin
            nxt = tagged Valid oc_np.sub(truncate(pack(loc.set)));
        end

        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP READ NEIGHBOR: for (%0d,%0d) set=%0d idx=%0d tile=%h nk=%0d",
                 $time, px, py, rg_oc_nbr_ox, rg_oc_nbr_oy, loc.set, loc.idx, tt.t, nk_val));
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
        noc_out_fifo.enq(pack(
            msgLoad(px, py, loc, tt, nxt,
                    rg_oc_nbr_ox, rg_oc_nbr_oy,
                    rg_oc_nbr_epoch)));
        if (done_with_set) begin
            oc_read_active <= False;
            rg_oc_nbr_loc <= tagged Invalid;
            cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
            cnt_lines_read <= cnt_lines_read + 1;
        end else
            rg_oc_nbr_loc <= nxt;
    endrule

    // ================================================================
    // Check ack / consume data out
    // ================================================================
    // ================================================================
    // Drain stale loads (epoch mismatch)
    // ================================================================
    function Bool loadBufStale();
        if (load_buf.notEmpty) begin
            LoadBufEntry e = unpack(load_buf.first);
            return e.epoch != rg_epoch;
        end else
            return False;
    endfunction

    rule phase3_drain_stale (loadBufStale);
        LoadBufEntry e = unpack(load_buf.first);
        `PMU_L2(("[%0t] PMU[%0d,%0d] DRAIN_STALE: set=%0d idx=%0d tile=%h epoch=%0d (cur=%0d)",
                 $time, px, py, e.loc.set, e.loc.idx, e.data.t, e.epoch, rg_epoch));
        load_buf.deq;
    endrule

    // ================================================================
    // NoC message handler (incoming remote store or load response)
    // ================================================================
    rule phase5_noc_receive (noc_in_fifo.notEmpty);
        PMUNocMsg m = unpack(noc_in_fifo.first);
        if (m.hdr.target_x == px &&& m.hdr.target_y == py) begin
            if (!m.is_load) begin
                noc_in_fifo.deq;
                MsgStoreLoad sl = m.body;
                PMUStorageLoc loc = sl.loc;
                `PMU_L2(("[%0t] PMU[%0d,%0d] STORE NEIGHBOR: from (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d",
                         $time, px, py, m.hdr.origin_x, m.hdr.origin_y, loc.set, loc.idx, sl.data.t, sl.data.st));
                mem_data.upd(onAddr(loc.set, loc.idx), sl.data);
                cnt_tiles_recv_neighbor <= cnt_tiles_recv_neighbor + 1;
                if (sl.eos)
                    mem_nk.upd(onAddr(loc.set, loc.idx), NEXT_NONE);
                if (loc.idx > 0)
                    link_upd_fifo.enq(pack(LinkUpd {
                        prev: makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx - 1),
                        next_loc: loc, kind: NEXT_FRAME
                    }));
            end else if (load_buf.notFull) begin
                noc_in_fifo.deq;
                MsgStoreLoad sl = m.body;
                if (sl.epoch == rg_epoch) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] NOC_LOAD_RSP: set=%0d idx=%0d tile=%h from (%0d,%0d)",
                             $time, px, py, sl.loc.set, sl.loc.idx, sl.data.t,
                             m.hdr.origin_x, m.hdr.origin_y));
                    cnt_tiles_loaded <= cnt_tiles_loaded + 1;
                    PMUTaggedTile rsp_data = sl.data;
                    Bool frame_done = !isValid(sl.next);
                    if (sl.next matches tagged Valid .nloc)
                        frame_done = frame_done
                            || nloc.set != sl.loc.set
                            || nloc.kind != sl.loc.kind
                            || nloc.x != sl.loc.x
                            || nloc.y != sl.loc.y;
                    if (!isValid(sl.next))
                        rsp_data.st = rg_rank + rg_next_to_dequeue.Valid.st;
                    if (frame_done) begin
                        cnt_neighbor_lines_read <= cnt_neighbor_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end
                    LoadBufEntry entry = LoadBufEntry {
                        data: rsp_data, loc: sl.loc, next: sl.next,
                        epoch: sl.epoch,
                        dealloc: rg_next_to_dequeue.Valid.dealloc
                    };
                    load_buf.enq(pack(entry));
                end else begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] NOC_LOAD_RSP: STALE epoch=%0d (cur=%0d), discarding",
                             $time, px, py, sl.epoch, rg_epoch));
                end
            end
        end
    endrule

    // ================================================================
    // Transit routing (one per direction per channel)
    // ================================================================
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule phase4_transit_dealloc (fifo_in_dealloc[d].notEmpty); // TODO
            PMUDeallocMsg m = unpack(fifo_in_dealloc[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_dealloc[d].deq;
                `PMU_L2(("[%0t] PMU[%0d,%0d] DEALLOC RECV: freeing %s set=%0d (from %0d,%0d)",
                         $time, px, py,
                         m.body.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                         m.body.loc.set, m.hdr.origin_x, m.hdr.origin_y));
                if (m.body.loc.kind == LOC_OFFCHIP)
                    oc_freelist.free_safe(m.body.loc.set);
                else begin
                    freelist.free_safe(m.body.loc.set);
                    mem_nk.upd(onAddr(m.body.loc.set, 0), NEXT_PENDING);
                end
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_dealloc[pack(dd)].notFull) begin
                    fifo_in_dealloc[d].deq;
                    fifo_out_dealloc[pack(dd)].enq(pack(m));
                end
            end
        endrule

        rule phase4_transit_upd;
            PMUUpdMsg m = unpack(fifo_in_upd[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_upd[d].deq;
                link_upd_fifo.enq(pack(LinkUpd { prev: m.body.prev, next_loc: m.body.next_loc, kind: NEXT_SET }));
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd) begin
                    fifo_in_upd[d].deq;
                    fifo_out_upd[pack(dd)].enq(pack(m));
                end
            end
        endrule

    `ifdef DEBUG_PMU_L2
        rule display_pending_neighbor_in_req;
            `PMU_L2(("[%0t] PMU[%0d,%0d] PENDING_NEIGHBOR_IN_REQ: ", $time, px, py, fshow(fifo_in_req_data[d].first)));
        endrule 

        rule display_rg_next_neighbor_load;
            `PMU_L2(("[%0t] PMU[%0d,%0d] RG_NEXT_NEIGHBOR_LOAD: ", $time, px, py, fshow(rg_next_neighbor_load),
                     "  RG_OC_NBR_LOC: ", fshow(rg_oc_nbr_loc), "  OC_READ_ACTIVE: ", oc_read_active));
        endrule 
    `endif

        rule phase4_handle_req_data (fifo_in_req_data[d].notEmpty
                                     &&& (!isValid(rg_next_neighbor_load)
                                          || rg_neighbor_load_dir == fromInteger(d))
                                     &&& !isValid(rg_oc_nbr_loc));
            PMUReqDataMsg m = unpack(fifo_in_req_data[d].first);
            if (m.hdr.target_x == px &&& m.hdr.target_y == py) begin
                PMUStorageLoc loc = fromMaybe(m.body.loc, rg_next_neighbor_load);
                MsgReqLoad rl = m.body;

                if (loc.kind == LOC_ONCHIP) begin
                    NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
                    if (nk_val != NEXT_PENDING) begin
                        PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                    `PMU_L2(("[%0t] PMU[%0d,%0d] LOAD NEIGHBOR: for (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                                $time, px, py, m.hdr.origin_x, m.hdr.origin_y, loc.set, loc.idx, tt.t, tt.st, nk_val));

                        Maybe#(PMUStorageLoc) nxt_in_set = tagged Invalid;
                        Maybe#(PMUStorageLoc) nxt_snd = tagged Invalid;
                        PMUFrameId max_idx = frpsMaxIdx(loc.kind);
                        if (nk_val == NEXT_FRAME && loc.idx < max_idx) begin
                            nxt_in_set = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
                            nxt_snd = nxt_in_set;
                        end else if (nk_val == NEXT_SET)
                            nxt_snd = tagged Valid mem_np.sub(truncate(pack(loc.set)));

                        if (!isValid(nxt_in_set))
                            fifo_in_req_data[d].deq;

                        noc_out_fifo.enq(pack(
                            msgLoad(px, py, loc, tt, nxt_snd,
                                m.hdr.origin_x, m.hdr.origin_y,
                                rl.epoch)));

                        rg_next_neighbor_load <= nxt_in_set;
                        rg_neighbor_load_dir <= fromInteger(d);
                    end else begin
                        `PMU_L2(("[%0t] PMU[%0d,%0d] NEIGHBOR_REQ_BLOCKED: NEXT_PENDING at set=%0d idx=%0d for (%0d,%0d)",
                                 $time, px, py, loc.set, loc.idx, m.hdr.origin_x, m.hdr.origin_y));
                    end
                end else if (!oc_read_active) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] OC_NEIGHBOR_READ_START: for (%0d,%0d) set=%0d idx=%0d",
                             $time, px, py, m.hdr.origin_x, m.hdr.origin_y, loc.set, loc.idx));
                    oc_read_active      <= True;
                    start_offchip_latency <= True;
                    rg_oc_nbr_loc       <= tagged Valid loc;
                    rg_oc_nbr_ox        <= m.hdr.origin_x;
                    rg_oc_nbr_oy        <= m.hdr.origin_y;
                    rg_oc_nbr_epoch     <= rl.epoch;
                    fifo_in_req_data[d].deq;
                end
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd) begin
                    fifo_in_req_data[d].deq;
                    fifo_out_req_data[pack(dd)].enq(pack(m));
                end
            end
        endrule

    end

    function UInt#(8) distance(PMUCoord x1, PMUCoord y1, PMUCoord x2, PMUCoord y2);
        return extend((x1 > x2) ? (x1 - x2) : (x2 - x1)) + extend((y1 > y2) ? (y1 - y2) : (y2 - y1));
    endfunction

    function Bool other_is_further(
        PMUCoord me_x, PMUCoord me_y,
        PMUCoord other_x, PMUCoord other_y,
        PMUCoord source_x, PMUCoord source_y
    );
        // Return true if (other_x, other_y) is further from (source_x, source_y) than (me_x, me_y) (by Manhattan distance)
        return distance(other_x, other_y, source_x, source_y) > distance(me_x, me_y, source_x, source_y);
    endfunction

    // ================================================================
    // Handle incoming space requests (depth-1 only, no forwarding)
    // Give local or remote sets; anti-thrash prevents giving back
    // to the same direction the set was originally found from.
    // ================================================================
    rule phase6c_space_req;
        Maybe#(Bit#(2)) found_dir = tagged Invalid;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!isValid(found_dir) && fifo_in_req_space[i].notEmpty && fifo_out_rsp_space[i].notFull)
                found_dir = tagged Valid fromInteger(i);

        if (found_dir matches tagged Valid .d) begin
            fifo_in_req_space[d].deq;
            PMUReqSpaceMsg request = unpack(fifo_in_req_space[d].first);

            if (isBusyStoring()) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: busy storing, NO to dir %0d",
                         $time, px, py, d));
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));

            end else if (rg_next_free matches tagged Valid .nf &&& nf.idx == 0 &&& nf.kind == LOC_ONCHIP) begin                
                if (other_is_further(
                    px, py, 
                    request.hdr.origin_x, request.hdr.origin_y, 
                    nf.x, nf.y)) begin
                    if (locIsLocal(nf, px, py))
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: giving local set=%0d to dir %0d",
                                $time, px, py, nf.set, d));
                    else
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: passing along remote set=%0d at (%0d,%0d) to dir %0d",
                                $time, px, py, nf.set, nf.x, nf.y, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspYes(px, py, nf)));
                    rg_next_free <= tagged Invalid;
                    rg_space_found_dir <= tagged Invalid;
                end else begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: anti-thrash block, NO to dir %0d (set from same dir)",
                             $time, px, py, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
                end

            end else begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: nothing available, NO to dir %0d",
                         $time, px, py, d));
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
            end
        end
    endrule
    
    // ================================================================
    // Handle space responses (self-request only, no forwarding)
    // Process ALL pending responses in one cycle and pick the nearest YES.
    // ================================================================
    function Bool hasSpaceResponse();
        Bool found = False;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (fifo_in_rsp_space[i].notEmpty) found = True;
        return found;
    endfunction

    (* preempts = "phase6d_handle_space_rsp, phase6c_space_req" *)
    rule phase6d_handle_space_rsp (rg_space_req_in_flight &&& hasSpaceResponse);

        // --- Pass 1: peek at all responses, find the nearest YES ---
        Maybe#(Bit#(2)) best_dir = tagged Invalid;
        UInt#(8) best_dist = 255;
        UInt#(8) num_responses = 0;
        Bool any_yes = False;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                num_responses = num_responses + 1;
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                if (r.body matches tagged Valid .space &&& !rg_got_space_yes) begin
                    any_yes = True;
                    UInt#(8) dx = extend((space.loc.x > px) ? (space.loc.x - px) : (px - space.loc.x));
                    UInt#(8) dy = extend((space.loc.y > py) ? (space.loc.y - py) : (py - space.loc.y));
                    UInt#(8) mdist = dx + dy;
                    if (!isValid(best_dir) || mdist < best_dist) begin
                        best_dir = tagged Valid fromInteger(i);
                        best_dist = mdist;
                    end
                end
            end
        end

        // --- Pass 2: dequeue all, accept best, collect deallocs ---
        Bool accepted_any = rg_got_space_yes;
        Maybe#(PMUStorageLoc) dealloc_loc_0 = tagged Invalid;
        Maybe#(PMUStorageLoc) dealloc_loc_1 = tagged Invalid;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                fifo_in_rsp_space[i].deq;

                if (r.body matches tagged Valid .space) begin
                    Bool is_best = isValid(best_dir) && fromMaybe(0, best_dir) == fromInteger(i);
                    if (is_best && !rg_got_space_yes) begin
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: ACCEPT dir %0d %s set=%0d at (%0d,%0d) dist=%0d",
                                 $time, px, py, i,
                                 space.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                                 space.loc.set, space.loc.x, space.loc.y, best_dist));
                        rg_next_free <= tagged Valid makeLoc(space.loc.kind, space.loc.x, space.loc.y, space.loc.set, 0);
                        rg_space_found_dir <= tagged Valid fromInteger(i);
                        accepted_any = True;
                    end else begin
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: DEALLOC extra YES dir %0d %s set=%0d at (%0d,%0d)",
                                 $time, px, py, i,
                                 space.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                                 space.loc.set, space.loc.x, space.loc.y));
                        if (!isValid(dealloc_loc_0))
                            dealloc_loc_0 = tagged Valid space.loc;
                        else
                            dealloc_loc_1 = tagged Valid space.loc;
                    end
                end else begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: NO from dir %0d", $time, px, py, i));
                end
            end
        end

        // Send first dealloc immediately; if it can't go or there's a second,
        // queue via pending register (single write path).
        Bool need_pending = False;
        PMUDeallocMsg pending_msg = ?;

        if (dealloc_loc_0 matches tagged Valid .loc0) begin
            let ddir = routingDirection(px, py, loc0.x, loc0.y);
            if (ddir matches tagged Valid .dd) begin
                fifo_out_dealloc[pack(dd)].enq(pack(
                    msgDealloc(px, py, loc0, loc0.x, loc0.y)));
                if (dealloc_loc_1 matches tagged Valid .loc1) begin
                    need_pending = True;
                    pending_msg = msgDealloc(px, py, loc1, loc1.x, loc1.y);
                end
            end else begin
                need_pending = True;
                pending_msg = msgDealloc(px, py, loc0, loc0.x, loc0.y);
            end
        end

        if (need_pending) begin
            fifo_pending_remote_dealloc.enq(pending_msg);
        end

        // Update pending count (decrement by total dequeued)
        if (rg_space_resps_pending <= num_responses) begin
            rg_space_req_in_flight <= False;
            rg_space_resps_pending <= 0;
            if (!accepted_any) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: all neighbors said NO, offchip fallback",
                         $time, px, py));
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: offchip fallback set=%0d",
                             $time, px, py, os));
                    rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                    rg_space_found_dir <= tagged Invalid;
                    cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                end
            end
            rg_got_space_yes <= False;
        end else begin
            rg_space_resps_pending <= rg_space_resps_pending - num_responses;
            rg_got_space_yes <= accepted_any;
        end
    endrule

    // ================================================================
    // Allocate free space (local -> neighbor -> off-chip)
    // ================================================================
    (* preempts = "phase6_alloc, phase6c_space_req" *)
    rule phase6_alloc (!isValid(rg_next_free) &&& !rg_space_req_in_flight &&& !w_restoring);
        Maybe#(PMUSetId) alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: onchip set=%0d", $time, px, py, s));
            cnt_sets_allocated <= cnt_sets_allocated + 1;
            rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, s, 0);
            rg_space_found_dir <= tagged Invalid;
        end else if (valueOf(BFS_DEPTH) > 0) begin
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: sent %0d neighbor space requests",
                         $time, px, py, num_sent));
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
            end else begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: offchip fallback set=%0d (no neighbors reachable)",
                             $time, px, py, os));
                    rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                    rg_space_found_dir <= tagged Invalid;
                    cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                end
            end
        end else begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: offchip set=%0d (no neighbor support)",
                         $time, px, py, os));
                rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                rg_space_found_dir <= tagged Invalid;
                cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
            end
        end
    endrule

    // ================================================================
    // Periodic re-poll neighbors when storing off-chip
    // ===============================================================

    rule tick_repoll_timer (rg_repoll_timer > 0);
        rg_repoll_timer <= rg_repoll_timer - 1;
    endrule

    (* preempts = "phase6e_repoll, phase7_store" *)
    (* preempts = "phase7_store, phase6d_handle_space_rsp" *)
    (* preempts = "phase6_alloc, phase6e_repoll" *)
    (* preempts = "phase6e_repoll, phase6c_space_req" *)
    rule phase6e_repoll (rg_next_free matches tagged Valid .nf
                                   &&& nf.idx == 0
                                   &&& !rg_space_req_in_flight
                                   &&& (nf.kind == LOC_ONCHIP &&& !locIsLocal(nf, px, py)) || (nf.kind == LOC_OFFCHIP)
                                   &&& rg_repoll_timer == 0);


        // If we are currently pointing to the head of a set, but its either off-chip or not local, check if we
        // can replace it with a local one.
        if (!freelist.is_empty()) begin
            Maybe#(PMUSetId) local_set <- freelist.alloc();
            if (local_set matches tagged Valid .s) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] NEIGHBOR->LOCAL: returning neighbor set=%0d at (%0d,%0d), using local set=%0d",
                        $time, px, py, nf.set, nf.x, nf.y, s));
                fifo_pending_remote_dealloc.enq(msgDealloc(px, py, nf, nf.x, nf.y));
                rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, s, 0);
                rg_space_found_dir <= tagged Invalid;
            end 
        end else if (rg_next_free.Valid.kind == LOC_OFFCHIP && valueOf(BFS_DEPTH) > 0) begin 
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] REPOLL: sent %0d neighbor requests (offchip set=%0d)",
                        $time, px, py, num_sent, nf.set));
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
                oc_freelist.free_safe(nf.set);
                cnt_oc_sets_freed_repoll <= cnt_oc_sets_freed_repoll + 1;
                rg_next_free <= tagged Invalid;
                rg_space_found_dir <= tagged Invalid;
            end
        end 
        rg_repoll_timer <= 16;
    endrule

    // ================================================================
    // Drain pending remote dealloc
    // ================================================================
    rule drain_pending_dealloc;
        PMUDeallocMsg dm = fifo_pending_remote_dealloc.first;
        let dir = routingDirection(px, py, dm.hdr.target_x, dm.hdr.target_y);
        if (dir matches tagged Valid .dd) begin
            
            fifo_out_dealloc[pack(dd)].enq(pack(dm));
            `PMU_L2(("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: drained pending to (%0d,%0d) set=%0d",
                     $time, px, py, dm.hdr.target_x, dm.hdr.target_y, dm.body.loc.set));
            fifo_pending_remote_dealloc.deq;
        end
    endrule

    rule drain_ack_remote_dealloc;
        PMUDeallocMsg dm = fifo_ack_remote_dealloc.first;
        let dir = routingDirection(px, py, dm.hdr.target_x, dm.hdr.target_y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(dm));
            `PMU_L2(("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: drained ack-remote to (%0d,%0d) set=%0d",
                     $time, px, py, dm.hdr.target_x, dm.hdr.target_y, dm.body.loc.set));
            fifo_ack_remote_dealloc.deq;
        end
    endrule

    rule drain_pending_ack_dealloc if (tpl_1(fifo_pending_ack_dealloc.first) == LOC_OFFCHIP || tpl_1(fifo_pending_ack_dealloc.first) == LOC_ONCHIP);
        if (tpl_1(fifo_pending_ack_dealloc.first) == LOC_OFFCHIP) begin
            oc_freelist.free_safe(tpl_2(fifo_pending_ack_dealloc.first));
            oc_nk.upd(ocAddr(tpl_2(fifo_pending_ack_dealloc.first), 0), NEXT_PENDING);
            cnt_oc_sets_freed <= cnt_oc_sets_freed + 1;
        end else begin
            freelist.free_safe(tpl_2(fifo_pending_ack_dealloc.first));
            mem_nk.upd(onAddr(tpl_2(fifo_pending_ack_dealloc.first), 0), NEXT_PENDING);
            cnt_sets_freed <= cnt_sets_freed + 1;
        end
        fifo_pending_ack_dealloc.deq;
    endrule

    Wire#(Maybe#(ChannelMessageBits)) w_data_out_msg <- mkDWire(tagged Invalid);
    Wire#(Maybe#(LoadBufEntry)) w_load_buf_entry <- mkDWire(tagged Invalid);
    rule attach if (load_buf.notEmpty &&& !rg_pending_ack_data[0]);
        w_load_buf_entry <= tagged Valid unpack(load_buf.first);
        LoadBufEntry e = unpack(load_buf.first);
        if (e.epoch == rg_epoch) begin
            w_data_out_msg <= tagged Valid pack(ChannelMessage {
                body: tagged Tag_Inner tuple4(
                    tagged Tag_Tile e.data.t,
                    e.data.st, my_stage + 1, 0),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                ctr: 0
            });
        end
    endrule

    PulseWire do_deq <- mkPulseWire;
    rule deq if (do_deq);
        load_buf.deq;
    endrule

    (*preempts = "deq, deq_failed" *)
    rule deq_failed if (do_deq);
        `PMU_L2(("[%0t] PMU[%0d,%0d] DATA_OUT: deq failed", $time, px, py));
    endrule 

    rule do_ack if (rg_pending_ack_data[1] &&& w_load_buf_entry matches tagged Valid .e);
        `PMU_L1(("[%0t] PMU[%0d,%0d] DATA_OUT: set=%0d idx=%0d origin x=%0d y=%0d tile=%h st=%0d",
        $time, px, py, e.loc.set, e.loc.idx, e.loc.x, e.loc.y, e.data.t, e.data.st));
        cnt_data_out <= cnt_data_out + 1;
        
        if (e.next matches tagged Valid .nloc) begin
            PMUReadReq nreq = PMUReadReq { 
                kind: nloc.kind, 
                x: nloc.x, 
                y: nloc.y, 
                set: nloc.set, 
                idx: nloc.idx, 
                dealloc: rg_next_to_dequeue.Valid.dealloc, 
                st: rg_next_to_dequeue.Valid.st };
            rg_next_to_dequeue <= tagged Valid nreq;
        end else begin
            rg_next_to_dequeue <= tagged Invalid;
        end

        // If we are at the last position of a set, we want to issue a load for the next set.
        // Only update if phase8/phase9 haven't already set rg_next_pending_load.
        `PMU_L2(("[%0t] PMU[%0d,%0d] do_ack DIAG: whas=%b nxt_valid=%b loc_kind=%0d nxt_kind=%0d loc_set=%0d nxt_set=%0d pend_valid=%b",
            $time, px, py,
            isValid(w_load_buf_entry),
            isValid(e.next),
            pack(e.loc.kind),
            isValid(e.next) ? pack(fromMaybe(?, e.next).kind) : 1'b0,
            e.loc.set,
            isValid(e.next) ? fromMaybe(?, e.next).set : 0,
            isValid(rg_next_pending_load)));
        if (e.next matches tagged Valid .nloc
            &&& (nloc.set != e.loc.set || nloc.kind != e.loc.kind
                    || nloc.x != e.loc.x || nloc.y != e.loc.y)
            &&& !isValid(rg_next_pending_load)) begin
            `PMU_L2(("[%0t] PMU[%0d,%0d] NEXT_PENDING_LOAD (do_ack): ", $time, px, py, fshow(e.next)));
            rg_next_pending_load <= e.next;
        end else begin
            `PMU_L2(("[%0t] PMU[%0d,%0d] do_ack NO_PENDING: ", $time, px, py, fshow(e)));
        end

        if (e.dealloc) begin
            PMUFrameId max_idx = frpsMaxIdx(e.loc.kind);
            Bool last_frame = (e.loc.idx == max_idx)
                || !isValid(e.next)
                || (isValid(e.next) && fromMaybe(?, e.next).set != e.loc.set);
            if (last_frame && locIsLocal(e.loc, px, py)) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] DEALLOC: %s set=%0d",
                                $time, px, py,
                                e.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                                e.loc.set));
                fifo_pending_ack_dealloc.enq(tuple2(e.loc.kind, e.loc.set));
            end else if (last_frame && !locIsLocal(e.loc, px, py)) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: set=%0d at (%0d,%0d)",
                            $time, px, py, e.loc.set, e.loc.x, e.loc.y));
                fifo_ack_remote_dealloc.enq(msgDealloc(px, py, e.loc, e.loc.x, e.loc.y));
            end
        end

        do_deq.send();
        rg_pending_ack_data[1] <= False;
    endrule

    Wire#(Bool) w_data_out_activity <- mkDWire(False);
    Wire#(Bool) w_token_out_activity <- mkDWire(False);

`ifdef DEBUG_PMU_L1
    rule print_data_in;
        if (w_data_in_msg matches tagged Valid .msg) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] ATTACHED_DATA_IN: ", $time, px, py, fshow(msg.body)));
        end
    endrule 
`endif

    PulseWire ack_data_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_data_out if (ack_data_out);
        rg_pending_ack_data[0] <= True;
        w_data_out_activity <= True;
    endrule

    
    PulseWire ack_token_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_token_out if (ack_token_out);
        rg_pending_token_out[1] <= tagged Invalid;
        w_token_out_activity <= True;
    endrule

`ifdef DEBUG_PMU_L2
    rule display_pending_token_in;
        `PMU_L2(("[%0t] PMU[%0d,%0d] PENDING_TOKEN_IN: ", $time, px, py, fshow(w_token_in_msg)));
    endrule
    rule display_pending_data_in;
        `PMU_L2(("[%0t] PMU[%0d,%0d] PENDING_DATA_IN: ", $time, px, py, fshow(w_data_in_msg)));
    endrule 
`endif

    // ================================================================
    // CommitIFC interfaces
    // ================================================================
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_data_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_data_in_accept;
        endmethod
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_token_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_token_in_accept;
        endmethod
    endinterface

    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout();
            Maybe#(ChannelMessageBits) result = tagged Invalid;
            if (!rg_pending_ack_data[0])
                result = w_data_out_msg;
            return result;
        endmethod
        method Action ack();
            ack_data_out.send();
        endmethod
    endinterface

    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout();
            if (rg_pending_token_out[1] matches tagged Valid .tok) begin
                Bit#(64) loc_bits = zeroExtend(pack(tok.head));
                ChannelMessage tok_cm = ChannelMessage {
                    body: tagged Tag_Inner tuple4(
                        tagged Tag_Ref tuple2(loc_bits, True),
                        tok.st, my_stage + 1, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                return tagged Valid pack(tok_cm);
            end else
                return tagged Invalid;
        endmethod
        method Action ack();
            ack_token_out.send();
        endmethod
    endinterface

    interface out_req_space = map(toGet, fifo_out_req_space);
    interface out_rsp_space = map(toGet, fifo_out_rsp_space);
    interface out_dealloc   = map(toGet, fifo_out_dealloc);
    interface out_upd       = map(toGet, fifo_out_upd);
    interface out_req_data  = map(toGet, fifo_out_req_data);

    interface in_req_space = map(toPut, fifo_in_req_space);
    interface in_rsp_space = map(toPut, fifo_in_rsp_space);
    interface in_dealloc   = map(toPut, fifo_in_dealloc);
    interface in_upd       = map(toPut, fifo_in_upd);
    interface in_req_data  = map(toPut, fifo_in_req_data);

    interface noc_out = toGet(noc_out_fifo);
    interface noc_in  = toPut(noc_in_fifo);

    method ActionValue#(PMUSavedState) reconfigure(Maybe#(StopToken) new_rank) if (!rg_pending_ack_data[0]);
        w_reconfiguring.send();


        if (new_rank matches tagged Valid .r) begin
            configured <= SELECTED_BUT_NOT_CONFIGURED;
            rg_rank <= r;
        end else begin 
            configured <= NOT_SELECTED;
        end 

        PMUSavedState st = PMUSavedState {
            last_written: rg_last_written,
            next_to_dequeue: rg_next_to_dequeue,
            head: rg_head,
            rank: rg_rank,
            pending_token_out: rg_pending_token_out[0]
        };

        rg_epoch <= rg_epoch + 1;
        rg_head <= tagged Invalid;
        rg_last_written <= tagged Invalid;
        rg_next_to_dequeue <= tagged Invalid;
        rg_next_pending_load <= tagged Invalid;

        // If we're in the mid of a set, we cannot store the next data there. That would be incorrect.
        // But if it is at the front of a set, the set has been allocated for exactly this PMU.
        // And just freeing it would cause a memory leak. So we can just keep it, since
        // there should not be anything pointing to it at this point.
        if (rg_next_free matches tagged Valid .loc &&& loc.idx != 0) begin
            rg_next_free <= tagged Invalid;
        end
        rg_pending_token_out[0] <= tagged Invalid;
        
        return st;
    endmethod

    method Action restore(PMUSavedState st);
        w_restoring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            rg_last_written <= st.last_written;
            rg_next_to_dequeue <= st.next_to_dequeue;
            rg_head <= st.head;
            rg_rank <= st.rank;
            rg_next_pending_load <= isValid(st.next_to_dequeue) ? tagged Valid PMUStorageLoc { kind: st.next_to_dequeue.Valid.kind, x: st.next_to_dequeue.Valid.x, y: st.next_to_dequeue.Valid.y, set: st.next_to_dequeue.Valid.set, idx: st.next_to_dequeue.Valid.idx }: tagged Invalid;
            rg_pending_token_out[0] <= st.pending_token_out;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            rg_last_written <= tagged Invalid;
            rg_next_to_dequeue <= tagged Invalid;
            rg_head <= tagged Invalid;
            rg_next_pending_load <= tagged Invalid;
            rg_pending_token_out[0] <= tagged Invalid;
            configured <= CONFIGURED;
        end 
    endmethod 

    method Action set_rank(StopToken r);
        rg_rank <= r;
    endmethod

    method Bool is_active();
        return w_data_in_accept || w_token_in_accept || w_data_out_activity || w_token_out_activity;
    endmethod

    method Action print_stats();
        UInt#(32) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(32) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        $display("+----------------------------------------------------------");
        $display("| PMU [%0d,%0d]  (%0d on-chip sets, %0d off-chip sets, %0d tiles/set)",
                 px, py, valueOf(SETS), valueOf(OFFCHIP_SETS), valueOf(FRAMES_PER_SET));
        $display("+----------------------------------------------------------");
        $display("| Lines written:    %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                 cnt_lines_written, cnt_local_lines_written, cnt_offchip_lines_written, cnt_neighbor_lines_written);
        $display("| Lines read:       %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                 cnt_lines_read, cnt_local_lines_read, cnt_offchip_lines_read, cnt_neighbor_lines_read);
        UInt#(32) total_stored = cnt_tiles_stored_onchip + cnt_offchip_tiles_written
                               + cnt_tiles_sent_neighbor + cnt_tiles_recv_neighbor;
        $display("| Tiles stored:     %0d  (onchip: %0d, offchip: %0d, sent_nbr: %0d, recv_nbr: %0d)",
                 total_stored, cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                 cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor);
        $display("| Tiles loaded:     %0d", cnt_tiles_loaded);
        $display("| Off-chip tiles:   %0d written, %0d read", cnt_offchip_tiles_written, cnt_offchip_tiles_read);
        $display("| Data out (acks):  %0d", cnt_data_out);
        $display("+--");
        $display("| On-chip sets allocated: %0d   freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                 cnt_sets_allocated, cnt_sets_freed, onchip_in_use,
                 cnt_peak_onchip_sets, valueOf(SETS));
        $display("| Off-chip sets allocated: %0d  freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                 cnt_oc_sets_allocated, cnt_oc_sets_freed + cnt_oc_sets_freed_repoll, offchip_in_use,
                 cnt_peak_offchip_sets, valueOf(OFFCHIP_SETS));
        $display("| Total cycles: %0d", cnt_total_cycles);
        $display("+----------------------------------------------------------");
    endmethod

endmodule

endpackage
