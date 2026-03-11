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

module mkBSV_PMU#(PMUCoord px, PMUCoord py, Vector#(NUM_DIRS, Bool) neighbors)(BSV_PMU_IFC);

    Reg#(Maybe#(PMUStorageLoc)) rg_last_written      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_pending_load  <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out  <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_next_free          <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUStorageLoc)) rg_head               <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_load_issued         <- mkConfigReg(False);
    Reg#(Bool)                  rg_space_req_in_flight <- mkConfigReg(False);
    Reg#(StopToken)             rg_input_token_st      <- mkConfigReg(0);
    Reg#(Bool)                  rg_input_token_dealloc <- mkConfigReg(False);

    Reg#(UInt#(32)) rg_rank  <- mkConfigReg(1);
    Reg#(UInt#(32)) rg_epoch <- mkConfigReg(0);

    // On-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(ON_ADDR_W), PMUTaggedTile) mem_data <- mkRegFileFull;
    RegFile#(Bit#(ON_ADDR_W), NextKind)      mem_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(SETS)), PMUStorageLoc) mem_np <- mkRegFileFull;
    PMUFreeList#(SETS) freelist <- mkPMUFreeList;

    // Off-chip storage: RegFile (flat indexed)
    RegFile#(Bit#(OC_ADDR_W), PMUTaggedTile) oc_data <- mkRegFileFull;
    RegFile#(Bit#(OC_ADDR_W), NextKind)      oc_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), PMUStorageLoc) oc_np <- mkRegFileFull;
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUFreeList;

    PulseWire w_restoring    <- mkPulseWire;
    PulseWire w_reconfiguring <- mkPulseWire;

    Reg#(Bool)          oc_read_active   <- mkConfigReg(False);
    Reg#(UInt#(8))      oc_read_lat_rem  <- mkReg(0);
    Reg#(PMUStorageLoc) oc_read_loc      <- mkRegU;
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

    Reg#(Bool)       rg_pending_remote_dealloc <- mkConfigReg(False);
    Reg#(PMUDeallocMsg) rg_pending_dealloc_msg    <- mkRegU;

    Reg#(Int#(8))  rg_free_space_response_dir <- mkReg(-1);
    Reg#(Bool)     rg_free_space_needs_resp   <- mkReg(False);
    Reg#(UInt#(8)) rg_space_resps_pending     <- mkReg(0);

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
            if (u.kind == NEXT_SET)
                mem_np.upd(truncate(pack(u.prev.set)), u.next_loc);
        end
    endrule

    // ================================================================
    // Allocate free space
    // ================================================================
    rule phase6_alloc (!isValid(rg_next_free) &&& !rg_space_req_in_flight &&& !w_restoring);
        Maybe#(PMUSetId) alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            $display("[%0t] PMU[%0d,%0d] ALLOC: onchip set=%0d", $time, px, py, s);
            rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, s, 0);
        end else begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                $display("[%0t] PMU[%0d,%0d] ALLOC: offchip set=%0d", $time, px, py, os);
                rg_next_free <= tagged Valid makeLoc(LOC_OFFCHIP, px, py, os, 0);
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
    endrule

    // ================================================================
    // Store tile
    // ================================================================
    rule phase7_store (w_data_in_msg matches tagged Valid .cm
                       &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                       &&& inner_data matches tagged Tag_Tile .tile_data
                       &&& isValid(rg_next_free));
        PMUStorageLoc loc = fromMaybe(?, rg_next_free);
        PMUTaggedTile tt = PMUTaggedTile { t: tile_data, st: st_val };
        StopEval se = processStopToken(st_val, unpack(truncate(pack(rg_rank))));
        tt.st = se.new_st;

        Bool token_blocked = se.emit && isValid(rg_pending_token_out);
        if (!token_blocked && locIsLocal(loc, px, py)) begin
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
                    if (link_upd_fifo.notFull)
                        link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_FRAME }));
                end else if (locIsLocal(pv, px, py)) begin
                    if (link_upd_fifo.notFull)
                        link_upd_fifo.enq(pack(LinkUpd { prev: pv, next_loc: loc, kind: NEXT_SET }));
                end
            end

            w_data_in_accept <= True;

            PMUStorageLoc cur_head = isValid(rg_head) ? fromMaybe(?, rg_head) : loc;
            Bool had_head = isValid(rg_head);

            PMUFrameId max_idx = frpsMaxIdx(loc.kind);
            if (se.emit) begin
                $display("[%0t] PMU[%0d,%0d] TOKEN_OUT: head set=%0d idx=%0d st=%0d",
                         $time, px, py, cur_head.set, cur_head.idx, se.new_st);
                rg_pending_token_out <= tagged Valid TokenOut { head: cur_head, st: se.new_st };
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
    rule phase8_issue_load (isValid(rg_next_pending_load) &&& !rg_load_issued
                            &&& load_buf.notFull &&& !w_reconfiguring);
        PMUStorageLoc loc = fromMaybe(?, rg_next_pending_load);

        if (locIsLocal(loc, px, py) && loc.kind == LOC_ONCHIP) begin
            NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
            if (nk_val != NEXT_PENDING) begin
                PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                $display("[%0t] PMU[%0d,%0d] LOAD: set=%0d idx=%0d tile=%h st=%0d nk=%0d",
                         $time, px, py, loc.set, loc.idx, tt.t, tt.st, nk_val);
                Maybe#(PMUStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
                else if (nk_val == NEXT_SET)
                    nxt = tagged Valid mem_np.sub(truncate(pack(loc.set)));

                if (nk_val == NEXT_NONE)
                    tt.st = unpack(truncate(pack(rg_rank))) + rg_input_token_st;

                LoadBufEntry entry = LoadBufEntry {
                    data: tt, loc: loc, next: nxt,
                    epoch: rg_epoch, dealloc: rg_input_token_dealloc
                };
                load_buf.enq(pack(entry));

                if (isValid(nxt))
                    rg_next_pending_load <= nxt;
                else
                    rg_load_issued <= True;
            end
        end else if (locIsLocal(loc, px, py) && loc.kind == LOC_OFFCHIP) begin
            if (!oc_read_active) begin
                oc_read_active <= True;
                oc_read_lat_rem <= fromInteger(valueOf(OFFCHIP_LATENCY));
                oc_read_loc <= loc;
                oc_read_epoch <= rg_epoch;
                oc_read_dealloc <= rg_input_token_dealloc;
                oc_read_input_st <= rg_input_token_st;
                rg_load_issued <= True;
            end
        end else begin
            let dir = routingDirection(px, py, loc.x, loc.y);
            if (dir matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    fifo_out_req_data[pack(dd)].enq(pack(
                        msgReqLoad(px, py, loc, rg_input_token_dealloc, rg_input_token_st,
                                   rg_epoch, loc.x, loc.y)));
                    rg_load_issued <= True;
                end
            end
        end
    endrule

    // ================================================================
    // Accept token
    // ================================================================
    rule phase8_accept_token (!isValid(rg_next_pending_load) &&& !rg_load_issued
                              &&& w_token_in_msg matches tagged Valid .cm
                              &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                              &&& inner_data matches tagged Tag_Ref .r);
        PMUStorageLoc head_loc = unpack(truncate(tpl_1(r)));
        $display("[%0t] PMU[%0d,%0d] TOKEN_IN: head set=%0d idx=%0d st=%0d dealloc=%0d",
                 $time, px, py, head_loc.set, head_loc.idx, st_val, tpl_2(r));
        rg_next_pending_load <= tagged Valid head_loc;
        rg_input_token_st <= st_val;
        rg_input_token_dealloc <= tpl_2(r);
        w_token_in_accept <= True;
    endrule

    // ================================================================
    // Off-chip read pipeline
    // ================================================================
    (* preempts = "phase9_offchip, phase8_issue_load" *)
    rule phase9_offchip (oc_read_active);
        if (oc_read_epoch < rg_epoch) begin
            oc_read_active <= False;
        end else if (oc_read_lat_rem > 0) begin
            oc_read_lat_rem <= oc_read_lat_rem - 1;
        end else if (load_buf.notFull) begin
            PMUStorageLoc loc = oc_read_loc;
            PMUTaggedTile tt = oc_data.sub(ocAddr(loc.set, loc.idx));
            NextKind nk_val = oc_nk.sub(ocAddr(loc.set, loc.idx));
            Maybe#(PMUStorageLoc) nxt = tagged Invalid;
            if (nk_val == NEXT_FRAME)
                nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
            else if (nk_val == NEXT_SET)
                nxt = tagged Valid oc_np.sub(truncate(pack(loc.set)));

            if (nk_val == NEXT_NONE)
                tt.st = unpack(truncate(pack(rg_rank))) + oc_read_input_st;

            LoadBufEntry entry = LoadBufEntry {
                data: tt, loc: loc, next: nxt,
                epoch: oc_read_epoch, dealloc: oc_read_dealloc
            };
            load_buf.enq(pack(entry));

            if (isValid(nxt)) begin
                PMUStorageLoc nloc = fromMaybe(?, nxt);
                if (nloc.kind == LOC_OFFCHIP && locIsLocal(nloc, px, py)) begin
                    oc_read_loc <= nloc;
                    oc_read_lat_rem <= fromInteger(valueOf(OFFCHIP_LATENCY));
                end else begin
                    oc_read_active <= False;
                    rg_next_pending_load <= nxt;
                    rg_load_issued <= False;
                end
            end else
                oc_read_active <= False;
        end
    endrule

    // ================================================================
    // Check ack / consume data out
    // ================================================================
    // ================================================================
    // Drain stale loads (epoch mismatch)
    // ================================================================

    PulseWire load_buf_deq <- mkPulseWireOR;
    
    LoadBufEntry do_drain_stale = unpack(load_buf.first);
    rule phase3_drain_stale (do_drain_stale.epoch != rg_epoch);
        $display("[%0t] PMU[%0d,%0d] DRAIN STALE: epoch=%0d rg_epoch=%0d",
                $time, px, py, do_drain_stale.epoch, rg_epoch);
        load_buf_deq.send();
    endrule

    (*fire_when_enabled*)
    rule drain_load_buf (load_buf_deq);
        load_buf.deq;
    endrule

    // ================================================================
    // NoC store handler
    // ================================================================
    rule phase5_noc_store (noc_in_fifo.notEmpty);
        PMUNocMsg m = unpack(noc_in_fifo.first);
        if (!m.is_load
            &&& m.hdr.target_x == px
            &&& m.hdr.target_y == py) begin
            noc_in_fifo.deq;
            MsgStoreLoad sl = m.body;
            PMUStorageLoc loc = sl.loc;
            mem_data.upd(onAddr(loc.set, loc.idx), sl.data);
            mem_nk.upd(onAddr(loc.set, loc.idx), NEXT_NONE);
            if (loc.idx > 0 && link_upd_fifo.notFull)
                link_upd_fifo.enq(pack(LinkUpd {
                    prev: makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx - 1),
                    next_loc: loc, kind: NEXT_FRAME
                }));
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
                if (m.body.loc.kind == LOC_OFFCHIP)
                    oc_freelist.free_set(m.body.loc.set);
                else
                    freelist.free_set(m.body.loc.set);
            end
        endrule

        rule phase4_transit_upd (fifo_in_upd[d].notEmpty);
            PMUUpdMsg m = unpack(fifo_in_upd[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_upd[d].deq;
                if (link_upd_fifo.notFull)
                    link_upd_fifo.enq(pack(LinkUpd { prev: m.body.prev, next_loc: m.body.next_loc, kind: NEXT_SET }));
            end
        endrule

        rule phase4_transit_req_data (fifo_in_req_data[d].notEmpty);
            PMUReqDataMsg m = unpack(fifo_in_req_data[d].first);
            if (m.hdr.target_x == px &&& m.hdr.target_y == py) begin
                MsgReqLoad rl = m.body;
                PMUStorageLoc loc = rl.loc;
                NextKind nk_val = mem_nk.sub(onAddr(loc.set, loc.idx));
                if (loc.kind == LOC_ONCHIP
                    &&& nk_val != NEXT_PENDING
                    &&& noc_out_fifo.notFull) begin
                    fifo_in_req_data[d].deq;
                    PMUTaggedTile tt = mem_data.sub(onAddr(loc.set, loc.idx));
                    Maybe#(PMUStorageLoc) nxt = tagged Invalid;
                    if (nk_val == NEXT_FRAME)
                        nxt = tagged Valid makeLoc(loc.kind, loc.x, loc.y, loc.set, loc.idx + 1);
                    else if (nk_val == NEXT_SET)
                        nxt = tagged Valid mem_np.sub(truncate(pack(loc.set)));
                    noc_out_fifo.enq(pack(
                        msgLoad(px, py, loc, tt, nxt,
                            m.hdr.origin_x, m.hdr.origin_y,
                            rl.epoch)));
                end
            end
        endrule

        rule phase6c_space_req (fifo_in_req_space[d].notEmpty &&& fifo_out_rsp_space[d].notFull);
            fifo_in_req_space[d].deq;
            fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
        endrule
    end

    rule show_data_out if (load_buf.notEmpty);
        LoadBufEntry e = unpack(load_buf.first);
        if (e.epoch == rg_epoch) begin         
            ChannelMessage out_cm = ChannelMessage {
                body: tagged Tag_Inner tuple4(
                    tagged Tag_Tile e.data.t,
                    e.data.st, 0, 0),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                ctr: 0
            };
            $display("[%0t] PMU[%0d,%0d] DATA_OUT: set=%0d idx=%0d tile=%h st=%0d",
                    $time, px, py, e.loc.set, e.loc.idx, e.data.t, e.data.st);
        end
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
        method Maybe#(ChannelMessageBits) dataout();
            if (load_buf.notEmpty) begin
                LoadBufEntry e = unpack(load_buf.first);
                if (e.epoch == rg_epoch) begin         
                    ChannelMessage out_cm = ChannelMessage {
                        body: tagged Tag_Inner tuple4(
                            tagged Tag_Tile e.data.t,
                            e.data.st, 0, 0),
                        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                        ctr: 0
                    };
                    return tagged Valid pack(out_cm);
                end else
                    return tagged Invalid;
            end else
                return tagged Invalid;
        endmethod
        method Action ack();
            LoadBufEntry e = unpack(load_buf.first);
            $display("[%0t] PMU[%0d,%0d] DATA_OUT: set=%0d idx=%0d tile=%h st=%0d",
                     $time, px, py, e.loc.set, e.loc.idx, e.data.t, e.data.st);
            load_buf_deq.send();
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
                        oc_freelist.free_safe(e.loc.set);
                    end else begin
                        if (rg_next_free matches tagged Valid .nf
                            &&& nf.kind == LOC_OFFCHIP
                            &&& nf.idx == 0) begin
                            $display("[%0t] PMU[%0d,%0d] DEALLOC SWAP: offchip set=%0d -> onchip set=%0d",
                                     $time, px, py, nf.set, e.loc.set);
                            oc_freelist.free_safe(nf.set);
                            rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, e.loc.set, 0);
                        end else if (!isValid(rg_next_free)) begin
                            rg_next_free <= tagged Valid makeLoc(LOC_ONCHIP, px, py, e.loc.set, 0);
                        end else begin
                            freelist.free_safe(e.loc.set);
                        end
                    end
                end
            end
            if (rg_load_issued) begin
                rg_next_pending_load <= e.next;
                if (!isValid(e.next))
                    rg_load_issued <= False;
            end else if (!isValid(e.next)) begin
                rg_next_pending_load <= tagged Invalid;
                rg_load_issued <= False;
            end
        endmethod
    endinterface

    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout();
            if (rg_pending_token_out matches tagged Valid .tok) begin
                Bit#(64) loc_bits = zeroExtend(pack(tok.head));
                ChannelMessage tok_cm = ChannelMessage {
                    body: tagged Tag_Inner tuple4(
                        tagged Tag_Ref tuple2(loc_bits, True),
                        tok.st, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                return tagged Valid pack(tok_cm);
            end else
                return tagged Invalid;
        endmethod
        method Action ack();
            rg_pending_token_out <= tagged Invalid;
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

    method ActionValue#(PMUSavedState) reconfigure(UInt#(32) new_rank);
        w_reconfiguring.send();

        PMUSavedState st = PMUSavedState {
            last_written: rg_last_written,
            next_pending_load: rg_next_pending_load,
            head: rg_head,
            next_free: rg_next_free,
            rank: rg_rank,
            input_token_st: rg_input_token_st,
            input_token_dealloc: rg_input_token_dealloc,
            epoch: rg_epoch
        };

        // If load_buf has unconsumed entries, the first one is the true
        // resume point (the pipeline may have run ahead of consumption).
        if (load_buf.notEmpty) begin
            LoadBufEntry first_e = unpack(load_buf.first);
            if (first_e.epoch == rg_epoch)
                st.next_pending_load = tagged Valid first_e.loc;
        end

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
        rg_next_pending_load <= tagged Invalid;
        rg_load_issued <= False;
        oc_read_active <= False;
        rg_pending_token_out <= tagged Invalid;
        rg_pending_remote_dealloc <= False;
        rg_input_token_st <= 0;
        rg_input_token_dealloc <= False;
        rg_rank <= new_rank;
        return st;
    endmethod

    method Action restore(PMUSavedState st);
        w_restoring.send();
        rg_last_written <= st.last_written;
        rg_next_pending_load <= st.next_pending_load;
        rg_head <= st.head;
        rg_next_free <= st.next_free;
        rg_rank <= st.rank;
        rg_input_token_st <= st.input_token_st;
        rg_input_token_dealloc <= st.input_token_dealloc;
        rg_epoch <= st.epoch;
        rg_load_issued <= False;
    endmethod

    method Action set_rank(UInt#(32) r);
        rg_rank <= r;
    endmethod

    method Bool is_active();
        return isValid(rg_next_pending_load)
            || isValid(rg_pending_token_out)
            || load_buf.notEmpty
            || oc_read_active;
    endmethod

endmodule

endpackage
