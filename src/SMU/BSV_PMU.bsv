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

    method ActionValue#(PMUSavedState) reconfigure(UInt#(32) new_rank);
    method Action restore(PMUSavedState state);
    method Action set_rank(UInt#(32) r);
    method Bool is_active();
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
    UInt#(ON_ADDR_W) addr = truncate(s) * fromInteger(valueOf(FRAMES_PER_SET)) + truncate(idx);
    return pack(addr);
endfunction

module mkBSV_PMU#(PMUCoord px, PMUCoord py, Vector#(NUM_DIRS, Bool) neighbors, Bit#(4) stage_position)(BSV_PMU_IFC);

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    Reg#(Maybe#(PMUStorageLoc)) rg_last_written      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_to_dequeue    <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_pending_load  <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_neighbor_load <- mkConfigReg(tagged Invalid);
    Reg#(Bit#(TLog#(NUM_DIRS)))  rg_neighbor_load_dir  <- mkConfigReg(0);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out[2]  <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_free          <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_head               <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_space_req_in_flight <- mkConfigReg(False);
    Reg#(StopToken)             rg_input_token_st      <- mkConfigReg(0);
    Reg#(Bool)                  rg_input_token_dealloc <- mkConfigReg(False);

    Reg#(Bool)                  rg_pending_ack_data[2]      <- mkCReg(2, False);

    Reg#(UInt#(32)) rg_rank  <- mkConfigReg(1);
    Reg#(UInt#(32)) rg_epoch <- mkConfigReg(0);

    // On-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(ON_ADDR_W), PMUTaggedTile) mem_data <- mkRegFileFull;
    RegFile#(Bit#(ON_ADDR_W), NextKind)      mem_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(SETS)), PMUStorageLoc) mem_np <- mkRegFileFull;
    PMUFreeList#(SETS) freelist <- mkPMUFreeList;
    Vector#(SETS, Reg#(Bool)) rg_neighbor_nk_set <- replicateM(mkConfigReg(False));

    // Off-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(OC_ADDR_W), PMUTaggedTile) oc_data <- mkRegFileFull;
    RegFile#(Bit#(OC_ADDR_W), NextKind)      oc_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), PMUStorageLoc) oc_np <- mkRegFileFull;
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUFreeList;

    PulseWire w_restoring    <- mkPulseWire;
    PulseWire w_reconfiguring <- mkPulseWire;

    Reg#(Bool)          oc_read_active   <- mkConfigReg(False);
    Reg#(UInt#(8))      oc_read_lat_rem  <- mkReg(0);
    Reg#(UInt#(32))     oc_read_epoch    <- mkReg(0);
    Reg#(Bool)          oc_read_dealloc  <- mkReg(False);
    Reg#(StopToken)     oc_read_input_st <- mkReg(0);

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

    FIFOF#(Tuple2#(LocKind, PMUSetId))      fifo_pending_ack_dealloc  <- mkFIFOF;

    Reg#(UInt#(8)) rg_space_resps_pending     <- mkReg(0);
    Reg#(Bool)     rg_got_space_yes           <- mkConfigReg(False);
    Reg#(Maybe#(Bit#(2))) rg_space_found_dir  <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_repoll_timer            <- mkConfigReg(0);

    Wire#(Maybe#(ChannelMessage)) w_data_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_data_in_accept <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) w_token_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_token_in_accept <- mkDWire(False);

    // data_out and token_out are served directly from load_buf and rg_pending_token_out
    // via the interface methods (no DWires needed)

    // Storage read helpers
    function PMUTaggedTile readTile(PMUStorageLoc loc);
        if (loc.kind == LOC_OFFCHIP)
            return oc_data.sub(ocAddr(loc.set, loc.idx));
        else
            return mem_data.sub(onAddr(loc.set, loc.idx));
    endfunction

    function NextKind readNK(PMUStorageLoc loc);
        if (loc.kind == LOC_OFFCHIP)
            return oc_nk.sub(ocAddr(loc.set, loc.idx));
        else
            return mem_nk.sub(onAddr(loc.set, loc.idx));
    endfunction

    function PMUStorageLoc readNP(PMUStorageLoc loc);
        if (loc.kind == LOC_OFFCHIP)
            return oc_np.sub(truncate(pack(loc.set)));
        else
            return mem_np.sub(truncate(pack(loc.set)));
    endfunction

    function Maybe#(PMUStorageLoc) chainNext(PMUStorageLoc loc);
        NextKind k = readNK(loc);
        if (k == NEXT_FRAME)
            return tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
        else if (k == NEXT_SET)
            return tagged Valid readNP(loc);
        else
            return tagged Invalid;
    endfunction

    function Bool isBusyStoring();
        Bool data_pending = isValid(w_data_in_msg);
        Bool partial_local = False;
        if (rg_next_free matches tagged Valid .nf
            &&& locIsLocal(nf, px, py) &&& nf.idx != 0)
            partial_local = True;
        return data_pending || partial_local;
    endfunction

    function Bool hasGiveableSet();
        if (rg_next_free matches tagged Valid .nf
            &&& locIsLocal(nf, px, py) &&& nf.kind == LOC_ONCHIP &&& nf.idx == 0)
            return True;
        else
            return False;
    endfunction

    // ================================================================
    // Apply link updates
    // ================================================================
    rule apply_link_update (link_upd_fifo.notEmpty);
        LinkUpd u = unpack(link_upd_fifo.first);
        link_upd_fifo.deq;
        if (u.prev.kind == LOC_OFFCHIP) begin
            oc_nk.upd(ocAddr(u.prev.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET)
                oc_np.upd(truncate(pack(u.prev.set)), u.next_loc);
        end else begin
            mem_nk.upd(onAddr(u.prev.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET) begin 
                $display("[%0t] PMU[%0d,%0d] APPLY_LINK_UPDATE: NEXT_SET: prev=%0d next=%0d", $time, px, py, u.prev.set, u.next_loc.set);
                mem_np.upd(truncate(pack(u.prev.set)), u.next_loc);
                rg_neighbor_nk_set[u.prev.set] <= True;
            end 
        end
    endrule

    // ================================================================
    // Allocate free space (local -> neighbor -> off-chip)
    // ================================================================
    rule phase6_alloc (!isValid(rg_next_free) &&& !rg_space_req_in_flight &&& !w_restoring);
        Maybe#(PMUSetId) alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            $display("[%0t] PMU[%0d,%0d] ALLOC: onchip set=%0d", $time, px, py, s);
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
                $display("[%0t] PMU[%0d,%0d] ALLOC: sent %0d neighbor space requests",
                         $time, px, py, num_sent);
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
            end else begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    $display("[%0t] PMU[%0d,%0d] ALLOC: offchip fallback set=%0d (no neighbors reachable)",
                             $time, px, py, os);
                    rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                    rg_space_found_dir <= tagged Invalid;
                end
            end
        end else begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                $display("[%0t] PMU[%0d,%0d] ALLOC: offchip set=%0d (no neighbor support)",
                         $time, px, py, os);
                rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                rg_space_found_dir <= tagged Invalid;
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
        $display("[%0t] PMU[%0d,%0d] OFFCHIP->ONCHIP: returning unused offchip set=%0d",
                 $time, px, py, nf.set);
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
        StopEval se = processStopToken(st_val, unpack(truncate(pack(rg_rank))));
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

        if (!token_blocked && !link_blocked && locIsLocal(loc, px, py)) begin
            $display("[%0t] PMU[%0d,%0d] STORE %s: set=%0d idx=%0d tile=%h st=%0d emit=%0d",
                     $time, px, py, loc.kind == LOC_ONCHIP ? "onchip" : "offchip", loc.set, loc.idx, tt.t, st_val, se.emit);
            if (loc.kind == LOC_ONCHIP) begin
                mem_data.upd(onAddr(loc.set, loc.idx), tt);
                mem_nk.upd(onAddr(loc.set, loc.idx), NEXT_NONE);
            end else begin
                oc_data.upd(ocAddr(loc.set, loc.idx), tt);
                oc_nk.upd(ocAddr(loc.set, loc.idx), NEXT_NONE);
            end

            if (rg_last_written matches tagged Valid .pv
                &&& !locEq(pv, loc)) begin
                if (pv.set == loc.set && pv.kind == loc.kind
                    && pv.x == loc.x && pv.y == loc.y) begin
                        link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_FRAME }));
                end else if (locIsLocal(pv, px, py)) begin
                        link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_SET }));
                end else begin
                    let udir = routingDirection(px, py, pv.x, pv.y);
                    if (udir matches tagged Valid .udd)
                        fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, pv, loc, pv.x, pv.y)));
                end
            end

            w_data_in_accept <= True;

            PMUStorageLoc cur_head = isValid(rg_head) ? fromMaybe(?, rg_head) : loc;
            Bool had_head = isValid(rg_head);

            PMUFrameId max_idx = frpsMaxIdx(loc.kind);
            if (se.emit) begin
                $display("[%0t] PMU[%0d,%0d] TOKEN_OUT: head kind=%0d set=%0d idx=%0d st=%0d",
                         $time, px, py, cur_head.kind, cur_head.set, cur_head.idx, se.new_st);
                rg_pending_token_out[0] <= tagged Valid TokenOut { head: cur_head, st: se.new_st };
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_next_free <= tagged Invalid;
            end else begin
                if (!had_head)
                    rg_head <= tagged Valid loc;
                rg_last_written <= tagged Valid loc;
                if (loc.idx >= max_idx)
                    rg_next_free <= tagged Invalid;
                else
                    rg_next_free <= tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            end

        end else if (!token_blocked && !link_blocked && !locIsLocal(loc, px, py)
                     && noc_out_fifo.notFull && remote_upd_ok) begin
            $display("[%0t] PMU[%0d,%0d] SENDING TO NEIGHBOR: (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d",
                     $time, px, py, loc.x, loc.y, loc.set, loc.idx, tt.t, st_val);
            noc_out_fifo.enq(pack(msgStore(px, py, loc, tt, tagged Invalid, loc.x, loc.y)));

            if (rg_last_written matches tagged Valid .pv &&& !locEq(pv, loc)) begin
                Bool same_set = pv.set == loc.set && pv.kind == loc.kind
                                && pv.x == loc.x && pv.y == loc.y;
                if (!same_set) begin
                    if (locIsLocal(pv, px, py)) begin
                        link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_SET }));
                    end else begin
                        let udir = routingDirection(px, py, pv.x, pv.y);
                        if (udir matches tagged Valid .udd)
                            fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, pv, loc, pv.x, pv.y)));
                    end
                end
            end

            w_data_in_accept <= True;

            PMUStorageLoc cur_head = isValid(rg_head) ? fromMaybe(?, rg_head) : loc;
            Bool had_head = isValid(rg_head);

            PMUFrameId max_idx = frpsMaxIdx(loc.kind);
            if (se.emit) begin
                $display("[%0t] PMU[%0d,%0d] TOKEN_OUT: head kind=%0d set=%0d idx=%0d st=%0d",
                         $time, px, py, cur_head.kind, cur_head.set, cur_head.idx, se.new_st);
                rg_pending_token_out[0] <= tagged Valid TokenOut { head: cur_head, st: se.new_st };
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_next_free <= tagged Invalid;
            end else begin
                if (!had_head)
                    rg_head <= tagged Valid loc;
                rg_last_written <= tagged Valid loc;
                if (loc.idx >= max_idx)
                    rg_next_free <= tagged Invalid;
                else
                    rg_next_free <= tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            end
        end
    endrule


    // ================================================================
    // Issue local load
    // ================================================================

    // rule display_regs;
    //     $display("rg_next_pending_load: %0d", fshow(rg_next_pending_load));
    //     $display("rg_next_to_dequeue: %0d", fshow(rg_next_to_dequeue));
    //     $display("rg_input_token_st: %0d", fshow(rg_input_token_st));
    //     $display("rg_input_token_dealloc: %0d", fshow(rg_input_token_dealloc));
    //     $display("rg_epoch: %0d", rg_epoch);
    //     $display("rg_next_pending_load: %0d", fshow(rg_next_pending_load));
    //     $display("rg_next_to_dequeue: %0d", fshow(rg_next_to_dequeue));
    //     $display("oc_read_active: %0d", oc_read_active);
    //     $display("w_reconfiguring: %0d", w_reconfiguring);
    //     $display("load_buf.notFull: %0d", load_buf.notFull);
    // endrule 

    Wire#(Bool) start_offchip_latency <- mkDWire(False);
    rule phase8_issue_load (isValid(rg_next_pending_load)
                            &&& load_buf.notFull &&& !w_reconfiguring &&& !oc_read_active);


        $display("Issue load: %0d", $time);
        PMUStorageLoc loc = fromMaybe(?, rg_next_pending_load);

        if (locIsLocal(loc, px, py) && loc.kind == LOC_ONCHIP) begin
            NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
            if (nk_val != NEXT_PENDING) begin
                PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                $display("[%0t] PMU[%0d,%0d] LOAD: kind=%0d set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                         $time, px, py, loc.kind, loc.set, loc.idx, tt.t, tt.st, nk_val);
                Maybe#(PMUStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
                else if (nk_val == NEXT_SET)
                    nxt = tagged Valid mem_np.sub(truncate(pack(loc.set)));

                if (nk_val == NEXT_NONE)
                    tt.st = unpack(truncate(pack(rg_rank))) + rg_input_token_st;
                else
                    $display("[%0t] PMU[%0d,%0d] ELSE-CASE LOAD: set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                             $time, px, py, loc.set, loc.idx, tt.t, tt.st, nk_val);
                LoadBufEntry entry = LoadBufEntry {
                    data: tt, loc: loc, next: nxt,
                    epoch: rg_epoch, dealloc: rg_input_token_dealloc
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
                end 
            end
        end else if (locIsLocal(loc, px, py) && loc.kind == LOC_OFFCHIP) begin
            if (!oc_read_active) begin
                oc_read_active <= True;
                start_offchip_latency <= True;
                oc_read_epoch <= rg_epoch;
                oc_read_dealloc <= rg_input_token_dealloc;
                oc_read_input_st <= rg_input_token_st;
            end
        end else begin
            let dir = routingDirection(px, py, loc.x, loc.y);
            if (dir matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    fifo_out_req_data[pack(dd)].enq(pack(
                        msgReqLoad(px, py, loc, rg_input_token_dealloc, rg_input_token_st,
                                   rg_epoch, loc.x, loc.y)));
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
                              &&& inner_data matches tagged Tag_Ref .r);
        PMUStorageLoc head_loc = unpack(truncate(tpl_1(r)));
        $display("[%0t] PMU[%0d,%0d] TOKEN_IN: head kind=%0d set=%0d idx=%0d st=%0d dealloc=%0d",
                 $time, px, py, head_loc.kind, head_loc.set, head_loc.idx, st_val, tpl_2(r));
        rg_next_pending_load <= tagged Valid head_loc;
        rg_next_to_dequeue <= tagged Valid head_loc;
        rg_input_token_st <= st_val;
        rg_input_token_dealloc <= tpl_2(r);
        w_token_in_accept <= True;
    endrule

    // ================================================================
    // Off-chip read pipeline
    // ================================================================
    (* preempts = "phase9_offchip, phase8_issue_load" *)
    rule phase9_offchip (oc_read_active &&& rg_next_pending_load matches tagged Valid .loc &&& oc_read_lat_rem == 0);
        $display("[%0t] PMU[%0d,%0d] OFFCHIP READ: epoch=%0d lat_rem=%0d", $time, px, py, oc_read_epoch, oc_read_lat_rem);
        PMUTaggedTile tt = oc_data.sub(ocAddr(loc.set, loc.idx));
        NextKind nk_val = oc_nk.sub(ocAddr(loc.set, loc.idx));
        Maybe#(PMUStorageLoc) nxt = tagged Invalid;
        Maybe#(PMUStorageLoc) next_pending_load = tagged Invalid;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            next_pending_load = nxt;
        end else begin
            if (nk_val == NEXT_SET)
                nxt = tagged Valid oc_np.sub(truncate(pack(loc.set)));
            oc_read_active <= False;
        end

        if (nk_val == NEXT_NONE)
            tt.st = unpack(truncate(pack(rg_rank))) + oc_read_input_st;

        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            epoch: oc_read_epoch, dealloc: oc_read_dealloc
        };
        load_buf.enq(pack(entry));
        
        rg_next_pending_load <= next_pending_load;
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
        $display("[%0t] PMU[%0d,%0d] DRAIN_STALE: set=%0d idx=%0d tile=%h epoch=%0d (cur=%0d)",
                 $time, px, py, e.loc.set, e.loc.idx, e.data.t, e.epoch, rg_epoch);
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
                $display("[%0t] PMU[%0d,%0d] STORE NEIGHBOR: from (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d",
                         $time, px, py, m.hdr.origin_x, m.hdr.origin_y, loc.set, loc.idx, sl.data.t, sl.data.st);
                mem_data.upd(onAddr(loc.set, loc.idx), sl.data);
                if (loc.idx == 0)
                    rg_neighbor_nk_set[loc.set] <= False;
                PMUFrameId max_idx = frpsMaxIdx(loc.kind);
                if (loc.idx == max_idx && rg_neighbor_nk_set[loc.set])
                    $display("[%0t] PMU[%0d,%0d] STORE NEIGHBOR: preserving NEXT_SET on set=%0d idx=%0d",
                             $time, px, py, loc.set, loc.idx);
                else
                    mem_nk.upd(onAddr(loc.set, loc.idx), NEXT_NONE);
                if (loc.idx > 0 && link_upd_fifo.notFull)
                    link_upd_fifo.enq(pack(LinkUpd {
                        prev: makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx - 1),
                        next_loc: loc, kind: NEXT_FRAME
                    }));
            end else if (load_buf.notFull) begin
                noc_in_fifo.deq;
                MsgStoreLoad sl = m.body;
                if (sl.epoch == rg_epoch) begin
                    $display("[%0t] PMU[%0d,%0d] NOC_LOAD_RSP: set=%0d idx=%0d tile=%h from (%0d,%0d)",
                             $time, px, py, sl.loc.set, sl.loc.idx, sl.data.t,
                             m.hdr.origin_x, m.hdr.origin_y);
                    PMUTaggedTile rsp_data = sl.data;
                    if (!isValid(sl.next))
                        rsp_data.st = unpack(truncate(pack(rg_rank))) + rg_input_token_st;
                    LoadBufEntry entry = LoadBufEntry {
                        data: rsp_data, loc: sl.loc, next: sl.next,
                        epoch: sl.epoch, dealloc: rg_input_token_dealloc
                    };
                    load_buf.enq(pack(entry));
                end else begin
                    $display("[%0t] PMU[%0d,%0d] NOC_LOAD_RSP: STALE epoch=%0d (cur=%0d), discarding",
                             $time, px, py, sl.epoch, rg_epoch);
                end
            end
        end
    endrule

    // ================================================================
    // Transit routing (one per direction per channel)
    // ================================================================
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule phase4_transit_dealloc (fifo_in_dealloc[d].notEmpty);
            PMUDeallocMsg m = unpack(fifo_in_dealloc[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_dealloc[d].deq;
                $display("[%0t] PMU[%0d,%0d] DEALLOC RECV: freeing %s set=%0d (from %0d,%0d)",
                         $time, px, py,
                         m.body.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                         m.body.loc.set, m.hdr.origin_x, m.hdr.origin_y);
                if (m.body.loc.kind == LOC_OFFCHIP)
                    oc_freelist.free_safe(m.body.loc.set);
                else
                    freelist.free_safe(m.body.loc.set);
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_dealloc[pack(dd)].notFull) begin
                    fifo_in_dealloc[d].deq;
                    fifo_out_dealloc[pack(dd)].enq(pack(m));
                end
            end
        endrule

        rule phase4_transit_upd (fifo_in_upd[d].notEmpty);
            PMUUpdMsg m = unpack(fifo_in_upd[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_upd[d].deq;
                if (link_upd_fifo.notFull)
                    link_upd_fifo.enq(pack(LinkUpd { prev: m.body.prev, next_loc: m.body.next_loc, kind: NEXT_SET }));
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_upd[pack(dd)].notFull) begin
                    fifo_in_upd[d].deq;
                    fifo_out_upd[pack(dd)].enq(pack(m));
                end
            end
        endrule

        rule phase4_handle_req_data (fifo_in_req_data[d].notEmpty
                                     &&& (!isValid(rg_next_neighbor_load)
                                          || rg_neighbor_load_dir == fromInteger(d)));
            PMUReqDataMsg m = unpack(fifo_in_req_data[d].first);
            if (m.hdr.target_x == px &&& m.hdr.target_y == py) begin
                PMUStorageLoc loc = fromMaybe(m.body.loc, rg_next_neighbor_load);
                MsgReqLoad rl = m.body;

                NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
                if (nk_val != NEXT_PENDING) begin
                    PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                    $display("[%0t] PMU[%0d,%0d] LOAD NEIGHBOR: for (%0d,%0d) set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                                $time, px, py, m.hdr.origin_x, m.hdr.origin_y, loc.set, loc.idx, tt.t, tt.st, nk_val);

                    Maybe#(PMUStorageLoc) nxt_in_set = tagged Invalid;
                    Maybe#(PMUStorageLoc) nxt_snd = tagged Invalid;
                    if (nk_val == NEXT_FRAME) begin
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
                end
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_req_data[pack(dd)].notFull) begin
                    fifo_in_req_data[d].deq;
                    fifo_out_req_data[pack(dd)].enq(pack(m));
                end
            end
        endrule

    end

    // rule show_data_out if (load_buf.notEmpty);
    //     LoadBufEntry e = unpack(load_buf.first);
    //     if (e.epoch == rg_epoch) begin         
    //         ChannelMessage out_cm = ChannelMessage {
    //             body: tagged Tag_Inner tuple4(
    //                 tagged Tag_Tile e.data.t,
    //                 e.data.st, my_stage + 1, 0),
    //             id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
    //             ctr: 0
    //         };
    //         $display("[%0t] PMU[%0d,%0d] DATA_OUT: set=%0d idx=%0d tile=%h st=%0d",
    //                 $time, px, py, e.loc.set, e.loc.idx, e.data.t, e.data.st);
    //     end
    // endrule


    // ================================================================
    // Handle incoming space requests (depth-1 only, no forwarding)
    // Give local or remote sets; anti-thrash prevents giving back
    // to the same direction the set was originally found from.
    // ================================================================
    (* preempts = "phase6_alloc, phase6c_space_req" *)
    rule phase6c_space_req;
        Maybe#(Bit#(2)) found_dir = tagged Invalid;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!isValid(found_dir) && fifo_in_req_space[i].notEmpty && fifo_out_rsp_space[i].notFull)
                found_dir = tagged Valid fromInteger(i);

        if (found_dir matches tagged Valid .d) begin
            fifo_in_req_space[d].deq;

            if (isBusyStoring()) begin
                $display("[%0t] PMU[%0d,%0d] SPACE_REQ: busy storing, NO to dir %0d",
                         $time, px, py, d);
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));

            end else if (rg_next_free matches tagged Valid .nf &&& nf.idx == 0 &&& nf.kind == LOC_ONCHIP) begin
                Bool anti_thrash = isValid(rg_space_found_dir) && fromMaybe(0, rg_space_found_dir) == d;
                if (!anti_thrash) begin
                    if (locIsLocal(nf, px, py))
                        $display("[%0t] PMU[%0d,%0d] SPACE_REQ: giving local set=%0d to dir %0d",
                                 $time, px, py, nf.set, d);
                    else
                        $display("[%0t] PMU[%0d,%0d] SPACE_REQ: passing along remote set=%0d at (%0d,%0d) to dir %0d",
                                 $time, px, py, nf.set, nf.x, nf.y, d);
                    fifo_out_rsp_space[d].enq(pack(msgRspYes(px, py, nf)));
                    rg_next_free <= tagged Invalid;
                    rg_space_found_dir <= tagged Invalid;
                end else begin
                    $display("[%0t] PMU[%0d,%0d] SPACE_REQ: anti-thrash block, NO to dir %0d (set from same dir)",
                             $time, px, py, d);
                    fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
                end

            end else begin
                $display("[%0t] PMU[%0d,%0d] SPACE_REQ: nothing available, NO to dir %0d",
                         $time, px, py, d);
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
                        $display("[%0t] PMU[%0d,%0d] SPACE_RSP: ACCEPT dir %0d %s set=%0d at (%0d,%0d) dist=%0d",
                                 $time, px, py, i,
                                 space.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                                 space.loc.set, space.loc.x, space.loc.y, best_dist);
                        rg_next_free <= tagged Valid makeLoc(space.loc.kind, space.loc.x, space.loc.y, space.loc.set, 0);
                        rg_space_found_dir <= tagged Valid fromInteger(i);
                        accepted_any = True;
                    end else begin
                        $display("[%0t] PMU[%0d,%0d] SPACE_RSP: DEALLOC extra YES dir %0d %s set=%0d at (%0d,%0d)",
                                 $time, px, py, i,
                                 space.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                                 space.loc.set, space.loc.x, space.loc.y);
                        if (!isValid(dealloc_loc_0))
                            dealloc_loc_0 = tagged Valid space.loc;
                        else
                            dealloc_loc_1 = tagged Valid space.loc;
                    end
                end else begin
                    $display("[%0t] PMU[%0d,%0d] SPACE_RSP: NO from dir %0d", $time, px, py, i);
                end
            end
        end

        // Send first dealloc immediately; if it can't go or there's a second,
        // queue via pending register (single write path).
        Bool need_pending = False;
        PMUDeallocMsg pending_msg = ?;

        if (dealloc_loc_0 matches tagged Valid .loc0) begin
            let ddir = routingDirection(px, py, loc0.x, loc0.y);
            if (ddir matches tagged Valid .dd &&& fifo_out_dealloc[pack(dd)].notFull) begin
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
                $display("[%0t] PMU[%0d,%0d] SPACE_RSP: all neighbors said NO, offchip fallback",
                         $time, px, py);
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    $display("[%0t] PMU[%0d,%0d] ALLOC: offchip fallback set=%0d",
                             $time, px, py, os);
                    rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
                    rg_space_found_dir <= tagged Invalid;
                end
            end
            rg_got_space_yes <= False;
        end else begin
            rg_space_resps_pending <= rg_space_resps_pending - num_responses;
            rg_got_space_yes <= accepted_any;
        end
    endrule

    // ================================================================
    // Periodic re-poll neighbors when storing off-chip
    // ================================================================
    rule tick_repoll_timer (rg_repoll_timer > 0);
        rg_repoll_timer <= rg_repoll_timer - 1;
    endrule

    (* preempts = "phase7_store, phase6e_repoll_neighbors" *)
    (* preempts = "phase6_alloc, phase6e_repoll_neighbors" *)
    (* preempts = "phase6e_repoll_neighbors, phase6c_space_req" *)
    rule phase6e_repoll_neighbors (rg_next_free matches tagged Valid .nf
                                   &&& nf.kind == LOC_OFFCHIP
                                   &&& nf.idx == 0
                                   &&& !rg_space_req_in_flight
                                   &&& rg_repoll_timer == 0);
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
            $display("[%0t] PMU[%0d,%0d] REPOLL: sent %0d neighbor requests (offchip set=%0d)",
                     $time, px, py, num_sent, nf.set);
            rg_space_req_in_flight <= True;
            rg_space_resps_pending <= num_sent;
            rg_got_space_yes <= False;
            oc_freelist.free_safe(nf.set);
            rg_next_free <= tagged Invalid;
            rg_space_found_dir <= tagged Invalid;
        end
        rg_repoll_timer <= 32;
    endrule

    // ================================================================
    // Swap neighbor back to local when self has free sets
    // ================================================================
    (* preempts = "phase7_store, phase6f_repoll_self" *)
    (* preempts = "phase6_alloc, phase6f_repoll_self" *)
    (* preempts = "phase6f_repoll_self, phase6c_space_req" *)
    rule phase6f_repoll_self (rg_next_free matches tagged Valid .nf
                              &&& nf.kind == LOC_ONCHIP
                              &&& !locIsLocal(nf, px, py)
                              &&& nf.idx == 0
                              &&& !freelist.is_empty());
        Maybe#(PMUSetId) local_set <- freelist.alloc();
        if (local_set matches tagged Valid .s) begin
            $display("[%0t] PMU[%0d,%0d] NEIGHBOR->LOCAL: returning neighbor set=%0d at (%0d,%0d), using local set=%0d",
                     $time, px, py, nf.set, nf.x, nf.y, s);
            fifo_pending_remote_dealloc.enq(msgDealloc(px, py, nf, nf.x, nf.y));
            rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, s, 0);
            rg_space_found_dir <= tagged Invalid;
        end
    endrule

    // ================================================================
    // Drain pending remote dealloc
    // ================================================================
    rule drain_pending_dealloc;
        PMUDeallocMsg dm = fifo_pending_remote_dealloc.first;
        let dir = routingDirection(px, py, dm.hdr.target_x, dm.hdr.target_y);
        if (dir matches tagged Valid .dd) begin
            
            fifo_out_dealloc[pack(dd)].enq(pack(dm));
            $display("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: drained pending to (%0d,%0d) set=%0d",
                     $time, px, py, dm.hdr.target_x, dm.hdr.target_y, dm.body.loc.set);
            fifo_pending_remote_dealloc.deq;
        end
    endrule

    rule drain_ack_remote_dealloc;
        PMUDeallocMsg dm = fifo_ack_remote_dealloc.first;
        let dir = routingDirection(px, py, dm.hdr.target_x, dm.hdr.target_y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(dm));
            $display("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: drained ack-remote to (%0d,%0d) set=%0d",
                     $time, px, py, dm.hdr.target_x, dm.hdr.target_y, dm.body.loc.set);
            fifo_ack_remote_dealloc.deq;
        end
    endrule

    rule drain_pending_ack_dealloc if (tpl_1(fifo_pending_ack_dealloc.first) == LOC_OFFCHIP || tpl_1(fifo_pending_ack_dealloc.first) == LOC_ONCHIP);
        if (tpl_1(fifo_pending_ack_dealloc.first) == LOC_OFFCHIP)
            oc_freelist.free_safe(tpl_2(fifo_pending_ack_dealloc.first));
        else
            freelist.free_safe(tpl_2(fifo_pending_ack_dealloc.first));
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
        $display("[%0t] PMU[%0d,%0d] DATA_OUT: deq failed", $time, px, py);
    endrule 

    rule do_ack if (rg_pending_ack_data[1]);
        LoadBufEntry e = fromMaybe(?, w_load_buf_entry);
        $display("[%0t] PMU[%0d,%0d] DATA_OUT: set=%0d idx=%0d origin x=%0d y=%0d tile=%h st=%0d",
        $time, px, py, e.loc.set, e.loc.idx, e.loc.x, e.loc.y, e.data.t, e.data.st);
        
        rg_next_to_dequeue <= e.next;
        
        // If we are at the last position of a set, we want to issue a load for the next set
        if (e.next matches tagged Valid .nloc
            &&& (nloc.set != e.loc.set || nloc.kind != e.loc.kind
                    || nloc.x != e.loc.x || nloc.y != e.loc.y))
            rg_next_pending_load <= e.next;

        if (e.dealloc) begin
            PMUFrameId max_idx = frpsMaxIdx(e.loc.kind);
            Bool last_frame = (e.loc.idx == max_idx)
                || !isValid(e.next)
                || (isValid(e.next) && fromMaybe(?, e.next).set != e.loc.set);
            if (last_frame && locIsLocal(e.loc, px, py)) begin
                $display("[%0t] PMU[%0d,%0d] DEALLOC: %s set=%0d",
                            $time, px, py,
                            e.loc.kind == LOC_OFFCHIP ? "offchip" : "onchip",
                            e.loc.set);
                if (e.loc.kind == LOC_OFFCHIP) begin
                    fifo_pending_ack_dealloc.enq(tuple2(LOC_OFFCHIP, e.loc.set));
                end else begin
                    if (rg_next_free matches tagged Valid .nf
                        &&& nf.kind == LOC_OFFCHIP
                        &&& nf.idx == 0
                        &&& !w_data_in_accept) begin
                        $display("[%0t] PMU[%0d,%0d] DEALLOC SWAP: offchip set=%0d -> onchip set=%0d",
                                    $time, px, py, nf.set, e.loc.set);
                        fifo_pending_ack_dealloc.enq(tuple2(LOC_OFFCHIP, nf.set));
                        rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, e.loc.set, 0);
                    end else if (!isValid(rg_next_free) && !w_data_in_accept) begin
                        rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, e.loc.set, 0);
                    end else begin
                        fifo_pending_ack_dealloc.enq(tuple2(LOC_ONCHIP, e.loc.set));
                    end
                end
            end else if (last_frame && !locIsLocal(e.loc, px, py)) begin
                $display("[%0t] PMU[%0d,%0d] DEALLOC_REMOTE: set=%0d at (%0d,%0d)",
                            $time, px, py, e.loc.set, e.loc.x, e.loc.y);
                fifo_ack_remote_dealloc.enq(msgDealloc(px, py, e.loc, e.loc.x, e.loc.y));
            end
        end

        do_deq.send();
        rg_pending_ack_data[1] <= False;
    endrule

    // ================================================================
    // CommitIFC interfaces
    // ================================================================
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits);
            w_data_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_data_in_accept;
        endmethod
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits);
            w_token_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_token_in_accept;
        endmethod
    endinterface

    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout() if (!rg_pending_ack_data[0]);
            return w_data_out_msg;
        endmethod
        method Action ack();
            rg_pending_ack_data[0] <= True;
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
            rg_pending_token_out[1] <= tagged Invalid;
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

    method ActionValue#(PMUSavedState) reconfigure(UInt#(32) new_rank) if (!rg_pending_ack_data[0]);
        w_reconfiguring.send();

        PMUSavedState st = PMUSavedState {
            last_written: rg_last_written,
            next_to_dequeue: rg_next_to_dequeue,
            head: rg_head,
            next_free: rg_next_free,
            rank: rg_rank,
            input_token_st: rg_input_token_st,
            input_token_dealloc: rg_input_token_dealloc,
            epoch: rg_epoch,
            pending_token_out: rg_pending_token_out[0]
        };

        // Free pre-allocated but empty set (idx==0) back to freelist
        // so it isn't leaked. The saved state records Invalid for next_free
        // since there's no data in that set to preserve.
        if (rg_next_free matches tagged Valid .nf &&& nf.idx == 0
            &&& locIsLocal(nf, px, py)) begin
            if (nf.kind == LOC_OFFCHIP)
                oc_freelist.free_safe(nf.set);
            else
                freelist.free_safe(nf.set);
            st.next_free = tagged Invalid;
        end

        rg_epoch <= rg_epoch + 1;
        rg_head <= tagged Invalid;
        rg_next_free <= tagged Invalid;
        rg_last_written <= tagged Invalid;
        rg_next_to_dequeue <= tagged Invalid;
        rg_next_pending_load <= tagged Invalid;
        oc_read_active <= False;
        rg_pending_token_out[0] <= tagged Invalid;
        rg_input_token_st <= 0;
        rg_input_token_dealloc <= False;
        rg_space_req_in_flight <= False;
        rg_space_resps_pending <= 0;
        rg_got_space_yes <= False;
        rg_space_found_dir <= tagged Invalid;
        rg_repoll_timer <= 0;
        rg_rank <= new_rank;
        return st;
    endmethod

    method Action restore(PMUSavedState st);
        w_restoring.send();
        rg_last_written <= st.last_written;
        rg_next_to_dequeue <= st.next_to_dequeue;
        rg_head <= st.head;
        rg_next_free <= st.next_free;
        rg_rank <= st.rank;
        rg_input_token_st <= st.input_token_st;
        rg_input_token_dealloc <= st.input_token_dealloc;
        rg_epoch <= st.epoch;
        rg_space_found_dir <= tagged Invalid;
        rg_next_pending_load <= st.next_to_dequeue;
        rg_pending_token_out[0] <= st.pending_token_out;
    endmethod

    method Action set_rank(UInt#(32) r);
        rg_rank <= r;
    endmethod

    method Bool is_active();
        return isValid(rg_next_to_dequeue)
            || isValid(rg_pending_token_out[0])
            || isValid(rg_next_pending_load);
    endmethod

endmodule

endpackage
