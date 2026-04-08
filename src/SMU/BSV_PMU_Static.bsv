package BSV_PMU_Static;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;
import RegFile::*;
import BRAM::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUFreeList::*;
import VPFreeList::*;

`include "DebugFlags.bsv"
`define DEBUG_PMU_L1 1
`define DEBUG_PMU_L2 1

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

interface BSV_PMU_Static_IFC;
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;

    interface Get#(OCWriteReqBits) oc_wr;
    interface Get#(OCReadReqBits)  oc_rd_req;
    interface Put#(OCReadRspBits)  oc_rd_rsp;

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority);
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

typedef struct {
    Bit#(OC_ADDR_W) addr;
    PMUTaggedTile   data;
} OCWriteReq deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(OCWriteReq))   OCWriteReqBits;
typedef Bit#(OC_ADDR_W)             OCReadReqBits;
typedef Bit#(SizeOf#(PMUTaggedTile)) OCReadRspBits;

module mkBSV_PMU_Static#(PMUCoord px, PMUCoord py, Bit#(4) stage_position)(BSV_PMU_Static_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    Reg#(Maybe#(VPStorageLoc)) rg_last_written         <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUReadReq))   rg_next_to_dequeue      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_pending_load    <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_free            <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPReference))  rg_head                 <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_pending_ack_data[2]  <- mkCReg(2, False);

    Reg#(Maybe#(VPReference))  rg_current_vp_ref       <- mkConfigReg(tagged Invalid);

    Reg#(StopToken) rg_rank  <- mkConfigReg(1);
    Reg#(Maybe#(UInt#(8))) rg_priority <- mkConfigReg(tagged Invalid);


    // On-chip tile data: BRAM (1-cycle read latency)
    BRAM_Configure bram_cfg = defaultValue;
    bram_cfg.memorySize = valueOf(ON_TOTAL_ENTRIES);
    bram_cfg.latency    = 1;
    BRAM2Port#(Bit#(ON_ADDR_W), Bit#(SizeOf#(PMUTaggedTile))) mem_bram <- mkBRAM2Server(bram_cfg);

    // On-chip metadata: RegFile (combinational reads)
    RegFile#(Bit#(ON_ADDR_W), NextKind)      mem_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(SETS)), VPReference)  mem_np   <- mkRegFileFull;
    PMUFreeList#(SETS) freelist <- mkPMUOnChipFreeList;

    // Off-chip tile data: routed through FIFO interfaces (no local storage)
    FIFOF#(OCWriteReqBits) oc_wr_fifo     <- mkSizedFIFOF(valueOf(FIFO_CAP));
    FIFOF#(OCReadReqBits)  oc_rd_req_fifo <- mkFIFOF;
    FIFOF#(OCReadRspBits)  oc_rd_rsp_fifo <- mkFIFOF;
    // Off-chip metadata: stays on-chip
    RegFile#(Bit#(OC_ADDR_W), NextKind)      oc_nk   <- mkRegFileFull;
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), VPReference) oc_np <- mkRegFileFull;
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUOffChipFreeList;

    // VP layer
    Vector#(TOTAL_VP_SPACE, Reg#(Maybe#(VPMapping))) virtual_to_physical <- replicateM(mkConfigReg(tagged Invalid));
    VPFreeListIfc#(TOTAL_VP_SPACE) vp_freelist <- mkPMUVPFreeList;

    // Eviction tracking: doubly-linked list indexed by physical on-chip set
    Vector#(SETS, Reg#(EvictListEntry)) evict_chain <- replicateM(mkConfigReg(EvictListEntry {
        vp: 0, rank: 0, next_set: tagged Invalid, prev_set: tagged Invalid
    }));
    Vector#(NUM_EVICT_RANKS, Reg#(Maybe#(PMUSetId))) evict_head <- replicateM(mkReg(tagged Invalid));
    FIFOF#(Tuple2#(PMUSetId, Maybe#(PMUSetId))) fifo_evict_prev_upd <- mkSizedFIFOF(4);
    FIFOF#(PMUSetId)                            fifo_evict_remove   <- mkSizedFIFOF(4);

    // Eviction state machine
    Reg#(Bool)           rg_evicting       <- mkReg(False);
    Reg#(PMUSetId)       rg_evict_src_set  <- mkReg(0);
    Reg#(PMUSetId)       rg_evict_dst_set  <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_vp       <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_nf_vp    <- mkReg(0);
    Reg#(PMUFrameId)     rg_evict_idx      <- mkReg(0);
    Reg#(UInt#(4))       rg_evict_phase    <- mkReg(0);

    UInt#(4) evict_max_phase = fromInteger(valueOf(FRAMES_PER_SET) - 1);

    // BRAM read pipeline registers -- load path
    Reg#(Bool)                  rg_load_bram_pending <- mkReg(False);
    Reg#(NextKind)              rg_load_saved_nk     <- mkRegU;
    Reg#(Maybe#(VPStorageLoc))  rg_load_saved_nxt    <- mkRegU;
    Reg#(VPStorageLoc)          rg_load_saved_loc    <- mkRegU;

    // BRAM read pipeline registers -- eviction path
    Reg#(Bool)     rg_evict_bram_pending <- mkReg(False);
    Reg#(NextKind) rg_evict_saved_nk     <- mkRegU;

    PulseWire w_reconfiguring <- mkPulseWire;

    Reg#(Bool) oc_read_active <- mkConfigReg(False);

    FIFOF#(LoadBufEntryBits) load_buf <- mkSizedFIFOF(fromInteger(valueOf(FRAMES_PER_SET)));

    FIFOF#(LinkUpdBits) link_upd_fifo <- mkSizedFIFOF(8);

    FIFOF#(VirtualPointer) fifo_pending_ack_dealloc <- mkSizedFIFOF(16);
    FIFOF#(VirtualPointer) fifo_pending_vp_free     <- mkSizedFIFOF(16);

    Reg#(UInt#(8)) rg_repoll_timer <- mkConfigReg(0);

    // Performance counters
    Reg#(UInt#(32)) cnt_tiles_stored_onchip    <- mkReg(0);
    Reg#(UInt#(32)) cnt_tiles_loaded           <- mkReg(0);
    Reg#(UInt#(32)) cnt_lines_written          <- mkReg(0);
    Reg#(UInt#(32)) cnt_lines_read             <- mkReg(0);
    Reg#(UInt#(32)) cnt_local_lines_written    <- mkReg(0);
    Reg#(UInt#(32)) cnt_local_lines_read       <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_lines_written  <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_lines_read     <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_tiles_written  <- mkReg(0);
    Reg#(UInt#(32)) cnt_offchip_tiles_read     <- mkReg(0);
    Reg#(UInt#(32)) cnt_sets_allocated         <- mkReg(0);
    Reg#(UInt#(32)) cnt_sets_freed             <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_allocated      <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_freed          <- mkReg(0);
    Reg#(UInt#(32)) cnt_oc_sets_freed_repoll   <- mkReg(0);
    Reg#(UInt#(32)) cnt_evictions              <- mkReg(0);
    Reg#(UInt#(32)) cnt_evicted_tiles_written  <- mkReg(0);
    Reg#(UInt#(32)) cnt_tokens_in              <- mkReg(0);
    Reg#(UInt#(32)) cnt_tokens_out             <- mkReg(0);
    Reg#(UInt#(32)) cnt_data_out               <- mkReg(0);
    Reg#(UInt#(32)) cnt_total_cycles           <- mkReg(0);
    Reg#(UInt#(32)) cnt_peak_onchip_sets       <- mkReg(0);
    Reg#(UInt#(32)) cnt_peak_offchip_sets      <- mkReg(0);

    rule count_cycles;
        cnt_total_cycles <= cnt_total_cycles + 1;
        UInt#(32) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(32) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (onchip_in_use > cnt_peak_onchip_sets)
            cnt_peak_onchip_sets <= onchip_in_use;
        if (offchip_in_use > cnt_peak_offchip_sets)
            cnt_peak_offchip_sets <= offchip_in_use;
    endrule

    Wire#(Maybe#(ChannelMessage)) w_data_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_data_in_accept <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) w_token_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_token_in_accept <- mkDWire(False);

    function VPMapping resolveVP(VirtualPointer vp) =
        fromMaybe(unpack(0), virtual_to_physical[vp]);

    // ================================================================
    // Apply link updates
    // ================================================================
    rule apply_link_update (link_upd_fifo.notEmpty);
        LinkUpd u = unpack(link_upd_fifo.first);
        link_upd_fifo.deq;
        VPMapping prev_map = resolveVP(u.prev.vp);
        if (prev_map.kind == LOC_OFFCHIP) begin
            oc_nk.upd(ocAddr(prev_map.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET)
                oc_np.upd(truncate(pack(prev_map.set)), u.next_ref);
        end else begin
            mem_nk.upd(onAddr(prev_map.set, u.prev.idx), u.kind);
            if (u.kind == NEXT_SET)
                mem_np.upd(truncate(pack(prev_map.set)), u.next_ref);
        end
    endrule

    // ================================================================
    // Apply deferred evict_chain prev_set updates
    // ================================================================
    rule apply_evict_prev_upd (fifo_evict_prev_upd.notEmpty);
        let upd = fifo_evict_prev_upd.first;
        fifo_evict_prev_upd.deq;
        PMUSetId target = tpl_1(upd);
        Maybe#(PMUSetId) new_prev = tpl_2(upd);
        EvictListEntry entry = evict_chain[target];
        evict_chain[target] <= EvictListEntry {
            vp: entry.vp, rank: entry.rank, next_set: entry.next_set,
            prev_set: new_prev
        };
    endrule

    // ================================================================
    // Eagerly unlink a freed on-chip set from the eviction chain
    // ================================================================
    rule apply_evict_remove (fifo_evict_remove.notEmpty);
        PMUSetId s = fifo_evict_remove.first;
        fifo_evict_remove.deq;
        EvictListEntry entry = evict_chain[s];

        if (!isValid(entry.prev_set))
            evict_head[entry.rank] <= entry.next_set;
        else begin
            PMUSetId prev = fromMaybe(?, entry.prev_set);
            EvictListEntry prev_entry = evict_chain[prev];
            evict_chain[prev] <= EvictListEntry {
                vp: prev_entry.vp, rank: prev_entry.rank,
                next_set: entry.next_set, prev_set: prev_entry.prev_set
            };
        end

        if (entry.next_set matches tagged Valid .nxt)
            fifo_evict_prev_upd.enq(tuple2(nxt, entry.prev_set));
    endrule

    // ================================================================
    // Free pending VPs
    // ================================================================
    rule drain_pending_vp_free (fifo_pending_vp_free.notEmpty);
        VirtualPointer vp = fifo_pending_vp_free.first;
        vp_freelist.free_safe(vp);
        virtual_to_physical[vp] <= tagged Invalid;
        fifo_pending_vp_free.deq;
    endrule

    // If we allocated off-chip but local on-chip space is now available, swap back
    rule phase6b_prefer_onchip (rg_next_free matches tagged Valid .nf
                                &&& nf.idx == 0
                                &&& resolveVP(nf.vp).kind == LOC_OFFCHIP
                                &&& !freelist.is_empty()
                                &&& !isValid(rg_next_to_dequeue));
        VPMapping nf_map = resolveVP(nf.vp);
        oc_freelist.free_safe(nf_map.set);
        rg_next_free <= tagged Invalid;
        rg_current_vp_ref <= tagged Invalid;
        fifo_pending_vp_free.enq(nf.vp);
    endrule

    function StopToken effectiveEvictRank() = isValid(rg_priority) ? fromMaybe(0, rg_priority) : rg_rank;

    // ================================================================
    // Store tile (all stores are local -- no neighbor path)
    // ================================================================
    (* preempts = "phase7_store, phase6b_prefer_onchip" *)
    (* preempts = "phase7_store, apply_evict_remove" *)
    rule phase7_store (w_data_in_msg matches tagged Valid .cm
                       &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                       &&& inner_data matches tagged Tag_Tile .tile_data
                       &&& rg_next_free matches tagged Valid .nf_guard
                       &&& !rg_evicting
                       &&& !w_reconfiguring);
        VPStorageLoc loc = nf_guard;
        PMUTaggedTile tt = PMUTaggedTile { t: tile_data, st: st_val, et: unpack(end_tok) };
        StopEval se = processStopToken(st_val, rg_rank);
        tt.st = se.new_st;

        Bool token_blocked = se.emit && isValid(rg_pending_token_out[0]);
        VPMapping loc_map = resolveVP(loc.vp);

        Bool need_link = (loc.idx > 0) || isValid(rg_last_written);
        Bool link_blocked = need_link && !link_upd_fifo.notFull;

        if (!token_blocked && !link_blocked) begin
            if (loc_map.kind == LOC_ONCHIP) begin
                mem_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx),
                    datain: pack(tt)
                });
                mem_nk.upd(onAddr(loc_map.set, loc.idx), NEXT_NONE);
            end else begin
                oc_wr_fifo.enq(pack(OCWriteReq {
                    addr: ocAddr(loc_map.set, loc.idx),
                    data: tt
                }));
                oc_nk.upd(ocAddr(loc_map.set, loc.idx), NEXT_NONE);
            end

            if (loc.idx > 0) begin
                link_upd_fifo.enq(pack(LinkUpd {
                    prev: makeVPLoc(loc.x, loc.y, loc.vp, loc.idx - 1),
                    next_ref: vpLocToRef(loc), kind: NEXT_FRAME
                }));
            end else if (rg_last_written matches tagged Valid .lw) begin
                link_upd_fifo.enq(pack(LinkUpd {
                    prev: lw,
                    next_ref: vpLocToRef(loc), kind: NEXT_SET
                }));
            end

            w_data_in_accept <= True;

            if (loc_map.kind == LOC_ONCHIP)
                cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
            else
                cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;

            PMUFrameId max_idx = frpsMaxIdx(loc_map.kind);
            Bool set_complete = se.emit || loc.idx >= max_idx;

            if (se.emit) begin
                VPReference tok_head = fromMaybe(vpLocToRef(loc), rg_head);
                rg_pending_token_out[0] <= tagged Valid TokenOut { head: tok_head, st: se.new_st, et: end_tok };
                rg_next_free <= tagged Invalid;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                cnt_tokens_out <= cnt_tokens_out + 1;
                cnt_lines_written <= cnt_lines_written + 1;
                if (loc_map.kind == LOC_ONCHIP)
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
            end else begin
                rg_last_written <= tagged Valid loc;
                if (!isValid(rg_head))
                    rg_head <= tagged Valid vpLocToRef(loc);
                if (loc.idx >= max_idx) begin
                    rg_next_free <= tagged Invalid;
                    cnt_lines_written <= cnt_lines_written + 1;
                    if (loc_map.kind == LOC_ONCHIP)
                        cnt_local_lines_written <= cnt_local_lines_written + 1;
                    else
                        cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                end else
                    rg_next_free <= tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            end

            if (set_complete && loc_map.kind == LOC_ONCHIP) begin
                StopToken evict_rank = effectiveEvictRank();
                if (evict_rank < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
                    evict_chain[loc_map.set] <= EvictListEntry {
                        vp: loc.vp,
                        rank: evict_rank,
                        next_set: evict_head[evict_rank],
                        prev_set: tagged Invalid
                    };
                    if (evict_head[evict_rank] matches tagged Valid .old_head)
                        fifo_evict_prev_upd.enq(tuple2(old_head, tagged Valid loc_map.set));
                    evict_head[evict_rank] <= tagged Valid loc_map.set;
                end
            end
        end
    endrule

    // ================================================================
    // Issue local load -- BRAM pipelined (on-chip req/rsp split)
    // ================================================================
    rule phase8_issue_load_req (isValid(rg_next_pending_load)
                                &&& !rg_load_bram_pending
                                &&& !rg_evicting
                                &&& load_buf.notFull &&& !w_reconfiguring &&& !oc_read_active &&& configured == CONFIGURED);

        VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
        VPMapping loc_map = resolveVP(loc.vp);

        if (loc_map.kind == LOC_ONCHIP) begin
            NextKind nk_val = mem_nk.sub(onAddr(loc_map.set, loc.idx));
            if (nk_val != NEXT_PENDING) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx), datain: ?
                });
                Maybe#(VPStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
                else if (nk_val == NEXT_SET) begin
                    VPReference np_ref = mem_np.sub(truncate(pack(loc_map.set)));
                    nxt = tagged Valid vpRefToLoc(np_ref, 0);
                end
                rg_load_saved_nk  <= nk_val;
                rg_load_saved_nxt <= nxt;
                rg_load_saved_loc <= loc;
                rg_load_bram_pending <= True;
            end
        end else begin
            oc_read_active <= True;
            oc_rd_req_fifo.enq(ocAddr(loc_map.set, loc.idx));
        end
    endrule

    rule phase8_issue_load_rsp (rg_load_bram_pending &&& load_buf.notFull);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        VPStorageLoc loc = rg_load_saved_loc;
        NextKind nk_val = rg_load_saved_nk;
        Maybe#(VPStorageLoc) nxt = rg_load_saved_nxt;

        cnt_tiles_loaded <= cnt_tiles_loaded + 1;

        if (nk_val == NEXT_NONE)
            tt.st = rg_rank + rg_next_to_dequeue.Valid.st;

        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            dealloc: rg_next_to_dequeue.Valid.dealloc
        };
        load_buf.enq(pack(entry));

        Bool pipelined = False;
        if (nxt matches tagged Valid .nloc &&& nloc.vp == loc.vp) begin
            VPMapping nloc_map = resolveVP(nloc.vp);
            if (nloc_map.kind == LOC_ONCHIP) begin
                NextKind next_nk = mem_nk.sub(onAddr(nloc_map.set, nloc.idx));
                if (next_nk != NEXT_PENDING) begin
                    mem_bram.portB.request.put(BRAMRequest {
                        write: False, responseOnWrite: False,
                        address: onAddr(nloc_map.set, nloc.idx), datain: ?
                    });
                    Maybe#(VPStorageLoc) next_nxt = tagged Invalid;
                    if (next_nk == NEXT_FRAME)
                        next_nxt = tagged Valid makeVPLoc(nloc.x, nloc.y, nloc.vp, nloc.idx + 1);
                    else if (next_nk == NEXT_SET) begin
                        VPReference np_ref = mem_np.sub(truncate(pack(nloc_map.set)));
                        next_nxt = tagged Valid vpRefToLoc(np_ref, 0);
                    end
                    rg_load_saved_nk  <= next_nk;
                    rg_load_saved_nxt <= next_nxt;
                    rg_load_saved_loc <= nloc;
                    pipelined = True;
                end
            end
            rg_next_pending_load <= nxt;
        end else begin
            rg_next_pending_load <= tagged Invalid;
            cnt_local_lines_read <= cnt_local_lines_read + 1;
            cnt_lines_read <= cnt_lines_read + 1;
        end

        if (!pipelined)
            rg_load_bram_pending <= False;
    endrule

    // ================================================================
    // Accept token
    // ================================================================
    rule phase8_accept_token (!isValid(rg_next_to_dequeue)
                              &&& w_token_in_msg matches tagged Valid .cm
                              &&& cm.body matches tagged Tag_Inner {.inner_data, .st_val, .inner_count, .end_tok}
                              &&& inner_data matches tagged Tag_Ref {.addr, .dealloc});
        VPReference head_ref = unpack(truncate(addr));
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);
        rg_next_pending_load <= tagged Valid head_loc;
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: head_ref.x, y: head_ref.y, vp: head_ref.vp, idx: 0,
            dealloc: dealloc, st: st_val
        };
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    // ================================================================
    // Off-chip read pipeline (local only)
    // ================================================================
    (* preempts = "phase9_offchip_local, phase8_issue_load_req" *)
    rule phase9_offchip_local (oc_read_active &&& oc_rd_rsp_fifo.notEmpty
                               &&& rg_next_pending_load matches tagged Valid .loc);
        VPMapping loc_map = resolveVP(loc.vp);
        PMUTaggedTile tt = unpack(oc_rd_rsp_fifo.first);
        oc_rd_rsp_fifo.deq;
        NextKind nk_val  = oc_nk.sub(ocAddr(loc_map.set, loc.idx));
        Maybe#(VPStorageLoc) nxt = tagged Invalid;
        Bool done_with_set = True;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            done_with_set = False;
        end else if (nk_val == NEXT_SET) begin
            VPReference np_ref = oc_np.sub(truncate(pack(loc_map.set)));
            nxt = tagged Valid vpRefToLoc(np_ref, 0);
        end

        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
        if (nk_val == NEXT_NONE)
            tt.st = rg_rank + rg_next_to_dequeue.Valid.st;
        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            dealloc: rg_next_to_dequeue.Valid.dealloc
        };
        load_buf.enq(pack(entry));
        if (done_with_set) begin
            oc_read_active <= False;
            rg_next_pending_load <= tagged Invalid;
            cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
            cnt_lines_read <= cnt_lines_read + 1;
        end else begin
            rg_next_pending_load <= nxt;
            let nxt_loc = fromMaybe(?, nxt);
            VPMapping nxt_map = resolveVP(nxt_loc.vp);
            oc_rd_req_fifo.enq(ocAddr(nxt_map.set, nxt_loc.idx));
        end
    endrule

    // ================================================================
    // Allocate free space (local on-chip -> off-chip, no neighbor BFS)
    // ================================================================
    rule phase6_alloc (!isValid(rg_next_free) &&& !rg_evicting);
        Bool have_vp = !vp_freelist.is_empty();
        Maybe#(PMUSetId) alloc_set = tagged Invalid;
        if (have_vp)
            alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            Maybe#(VirtualPointer) alloc_vp <- vp_freelist.alloc();
            if (alloc_vp matches tagged Valid .v) begin
                virtual_to_physical[v] <= tagged Valid VPMapping { kind: LOC_ONCHIP, set: s };
                cnt_sets_allocated <= cnt_sets_allocated + 1;
                rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
            end
        end else if (have_vp) begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                if (oc_vp matches tagged Valid .v) begin
                    virtual_to_physical[v] <= tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os };
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                    cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                end
            end
        end
    endrule

    // ================================================================
    // Periodic re-poll: swap off-chip back to on-chip when space opens
    // ================================================================
    rule tick_repoll_timer (rg_repoll_timer > 0);
        rg_repoll_timer <= rg_repoll_timer - 1;
    endrule

    (* preempts = "phase6e_repoll, phase7_store" *)
    (* preempts = "phase6_alloc, phase6e_repoll" *)
    rule phase6e_repoll (rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& !rg_evicting
                         &&& !isValid(rg_next_to_dequeue)
                         &&& resolveVP(nf.vp).kind != LOC_ONCHIP
                         &&& rg_repoll_timer == 0);

        if (!freelist.is_empty() && !vp_freelist.is_empty()) begin
            Maybe#(PMUSetId) local_set <- freelist.alloc();
            if (local_set matches tagged Valid .s) begin
                Maybe#(VirtualPointer) local_vp <- vp_freelist.alloc();
                if (local_vp matches tagged Valid .v) begin
                    virtual_to_physical[v] <= tagged Valid VPMapping { kind: LOC_ONCHIP, set: s };
                    VPMapping nf_map = resolveVP(nf.vp);
                    if (nf_map.kind == LOC_OFFCHIP)
                        oc_freelist.free_safe(nf_map.set);
                    fifo_pending_vp_free.enq(nf.vp);
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                end
            end
        end
        rg_repoll_timer <= 16;
    endrule

    // ================================================================
    // Lazy eviction: triggered when data is waiting and rg_next_free is off-chip
    // ================================================================
    function Maybe#(PMUSetId) findEvictCandidate();
        StopToken my_evict_rank = effectiveEvictRank();
        Maybe#(PMUSetId) candidate = tagged Invalid;

        Maybe#(UInt#(3)) best_rank = tagged Invalid;
        for (Integer r = valueOf(NUM_EVICT_RANKS) - 1; r >= 0; r = r - 1) begin
            if (!isValid(best_rank) && fromInteger(r) > my_evict_rank
                && isValid(evict_head[r]))
                best_rank = tagged Valid fromInteger(r);
        end

        if (best_rank matches tagged Valid .r) begin
            PMUSetId cand_set = fromMaybe(?, evict_head[r]);
            EvictListEntry entry = evict_chain[cand_set];
            VPMapping vp_map = resolveVP(entry.vp);
            if (vp_map.kind == LOC_ONCHIP && vp_map.set == cand_set)
                candidate = tagged Valid cand_set;
        end

        return candidate;
    endfunction

    (* preempts = "start_eviction, phase7_store" *)
    (* preempts = "start_eviction, apply_evict_remove" *)
    (* preempts = "start_eviction, phase6e_repoll" *)
    (* preempts = "start_eviction, phase6b_prefer_onchip" *)
    rule start_eviction (rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& resolveVP(nf.vp).kind == LOC_OFFCHIP
                         &&& isValid(w_data_in_msg)
                         &&& !rg_evicting
                         &&& !rg_load_bram_pending
                         &&& findEvictCandidate() matches tagged Valid .cand_set);
        VPMapping nf_map = resolveVP(nf.vp);
        EvictListEntry cand = evict_chain[cand_set];

        rg_evicting <= True;
        rg_evict_src_set <= cand_set;
        rg_evict_dst_set <= nf_map.set;
        rg_evict_vp <= cand.vp;
        rg_evict_nf_vp <= nf.vp;
        rg_evict_idx <= 0;
        rg_evict_phase <= 0;
        rg_next_free <= tagged Invalid;
        rg_current_vp_ref <= tagged Invalid;

        if (!isValid(cand.prev_set))
            evict_head[cand.rank] <= cand.next_set;

        if (cand.prev_set matches tagged Valid .prev) begin
            EvictListEntry prev_entry = evict_chain[prev];
            evict_chain[prev] <= EvictListEntry {
                vp: prev_entry.vp, rank: prev_entry.rank,
                next_set: cand.next_set, prev_set: prev_entry.prev_set
            };
        end
        if (cand.next_set matches tagged Valid .nxt)
            fifo_evict_prev_upd.enq(tuple2(nxt, cand.prev_set));
    endrule

    rule do_eviction_start (rg_evicting &&& !rg_evict_bram_pending
                            &&& rg_evict_phase <= evict_max_phase);
        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: onAddr(rg_evict_src_set, rg_evict_idx), datain: ?
        });
        rg_evict_saved_nk <= mem_nk.sub(onAddr(rg_evict_src_set, rg_evict_idx));
        rg_evict_bram_pending <= True;
    endrule

    rule do_eviction_step (rg_evicting &&& rg_evict_bram_pending);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        PMUFrameId max_idx = fromInteger(valueOf(FRAMES_PER_SET) - 1);
        NextKind nk = rg_evict_saved_nk;

        oc_wr_fifo.enq(pack(OCWriteReq {
            addr: ocAddr(rg_evict_dst_set, rg_evict_idx),
            data: tt
        }));
        oc_nk.upd(ocAddr(rg_evict_dst_set, rg_evict_idx), nk);

        if (nk == NEXT_SET) begin
            VPReference np_val = mem_np.sub(truncate(pack(rg_evict_src_set)));
            oc_np.upd(truncate(pack(rg_evict_dst_set)), np_val);
        end

        cnt_evicted_tiles_written <= cnt_evicted_tiles_written + 1;

        PMUFrameId next_idx = rg_evict_idx + 1;
        UInt#(4) next_phase = rg_evict_phase + 1;

        if (next_phase <= extend(max_idx)) begin
            mem_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False,
                address: onAddr(rg_evict_src_set, next_idx), datain: ?
            });
            rg_evict_saved_nk <= mem_nk.sub(onAddr(rg_evict_src_set, next_idx));
        end else begin
            rg_evict_bram_pending <= False;
        end

        rg_evict_idx <= next_idx;
        rg_evict_phase <= next_phase;
    endrule

    rule do_eviction_finish (rg_evicting &&& !rg_evict_bram_pending
                             &&& rg_evict_phase > evict_max_phase);
        virtual_to_physical[rg_evict_vp] <= tagged Valid VPMapping { kind: LOC_OFFCHIP, set: rg_evict_dst_set };
        freelist.free_safe(rg_evict_src_set);
        fifo_pending_vp_free.enq(rg_evict_nf_vp);
        cnt_evictions <= cnt_evictions + 1;
        rg_evicting <= False;
    endrule

    // ================================================================
    // Lazy cleanup of stale evict_chain heads
    // ================================================================
    Reg#(UInt#(3)) rg_evict_cleanup_rank <- mkReg(0);

    (* preempts = "phase7_store, cleanup_stale_evict_heads" *)
    rule cleanup_stale_evict_heads (!rg_evicting);
        UInt#(3) r = rg_evict_cleanup_rank;
        if (evict_head[r] matches tagged Valid .phys_set) begin
            EvictListEntry entry = evict_chain[phys_set];
            VPMapping vp_map = resolveVP(entry.vp);
            if (vp_map.kind != LOC_ONCHIP || vp_map.set != phys_set)
                evict_head[r] <= entry.next_set;
        end
        rg_evict_cleanup_rank <= (r == fromInteger(valueOf(NUM_EVICT_RANKS) - 1)) ? 0 : r + 1;
    endrule

    // ================================================================
    // Drain pending local deallocs
    // ================================================================
    (* preempts = "drain_pending_ack_dealloc, phase7_store" *)
    (* preempts = "drain_pending_ack_dealloc, phase6b_prefer_onchip" *)
    (* preempts = "drain_pending_ack_dealloc, phase6_alloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase6e_repoll" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_start" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_step" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_finish" *)
    (* preempts = "drain_pending_ack_dealloc, apply_link_update" *)
    (* preempts = "drain_pending_ack_dealloc, drain_pending_vp_free" *)
    rule drain_pending_ack_dealloc (fifo_pending_ack_dealloc.notEmpty);
        VirtualPointer vp = fifo_pending_ack_dealloc.first;
        VPMapping vp_map = resolveVP(vp);
        if (vp_map.kind == LOC_OFFCHIP) begin
            oc_freelist.free_safe(vp_map.set);
            oc_nk.upd(ocAddr(vp_map.set, 0), NEXT_PENDING);
            cnt_oc_sets_freed <= cnt_oc_sets_freed + 1;
        end else begin
            freelist.free_safe(vp_map.set);
            mem_nk.upd(onAddr(vp_map.set, 0), NEXT_PENDING);
            fifo_evict_remove.enq(vp_map.set);
            cnt_sets_freed <= cnt_sets_freed + 1;
        end
        fifo_pending_vp_free.enq(vp);
        fifo_pending_ack_dealloc.deq;
    endrule

    // ================================================================
    // Load buffer -> data_out pipeline
    // ================================================================
    Wire#(Maybe#(ChannelMessageBits)) w_data_out_msg <- mkDWire(tagged Invalid);
    Reg#(Maybe#(LoadBufEntry)) rg_load_buf_entry[2] <- mkCReg(2, tagged Invalid);

    rule attach if (load_buf.notEmpty &&& !rg_pending_ack_data[0]);
        rg_load_buf_entry[0] <= tagged Valid unpack(load_buf.first);
        LoadBufEntry e = unpack(load_buf.first);
        EndToken out_et = e.dealloc ? e.data.et : 0;
        w_data_out_msg <= tagged Valid pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(
                tagged Tag_Tile e.data.t,
                e.data.st, my_stage + 1, out_et),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
            ctr: 0
        });
    endrule

    PulseWire do_deq <- mkPulseWire;
    rule deq if (do_deq);
        load_buf.deq;
    endrule

    rule do_ack if (rg_pending_ack_data[1] &&& rg_load_buf_entry[1] matches tagged Valid .e);
        cnt_data_out <= cnt_data_out + 1;

        if (e.next matches tagged Valid .nloc) begin
            PMUReadReq nreq = PMUReadReq {
                x: nloc.x, y: nloc.y, vp: nloc.vp, idx: nloc.idx,
                dealloc: rg_next_to_dequeue.Valid.dealloc,
                st: rg_next_to_dequeue.Valid.st };
            rg_next_to_dequeue <= tagged Valid nreq;
        end else begin
            rg_next_to_dequeue <= tagged Invalid;
        end

        if (e.next matches tagged Valid .nloc
            &&& nloc.vp != e.loc.vp
            &&& !isValid(rg_next_pending_load)) begin
            rg_next_pending_load <= e.next;
        end

        if (e.dealloc) begin
            VPMapping e_map = resolveVP(e.loc.vp);
            PMUFrameId max_idx = frpsMaxIdx(e_map.kind);
            Bool last_frame = (e.loc.idx == max_idx)
                || !isValid(e.next)
                || (isValid(e.next) && fromMaybe(?, e.next).vp != e.loc.vp);
            if (last_frame)
                fifo_pending_ack_dealloc.enq(e.loc.vp);
        end

        do_deq.send();
        rg_pending_ack_data[1] <= False;
        rg_load_buf_entry[1] <= tagged Invalid;
    endrule

    Wire#(Bool) w_data_out_activity <- mkDWire(False);
    Wire#(Bool) w_token_out_activity <- mkDWire(False);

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

    // ================================================================
    // CommitIFC interfaces
    // ================================================================
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_data_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept() = w_data_in_accept;
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_token_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept() = w_token_in_accept;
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
            Maybe#(ChannelMessageBits) result = tagged Invalid;
            if (rg_pending_token_out[1] matches tagged Valid .tok) begin
                Bit#(64) ref_bits = zeroExtend(pack(tok.head));
                ChannelMessage tok_cm = ChannelMessage {
                    body: tagged Tag_Inner tuple4(
                        tagged Tag_Ref tuple2(ref_bits, True),
                        tok.st, my_stage + 1, tok.et),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                    ctr: 0
                };
                result = tagged Valid pack(tok_cm);
            end
            return result;
        endmethod
        method Action ack();
            ack_token_out.send();
        endmethod
    endinterface

    interface oc_wr     = toGet(oc_wr_fifo);
    interface oc_rd_req = toGet(oc_rd_req_fifo);
    interface oc_rd_rsp = toPut(oc_rd_rsp_fifo);

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority) if (!rg_pending_ack_data[0]);
        w_reconfiguring.send();

        if (new_rank matches tagged Valid .r) begin
            configured <= CONFIGURED;
            rg_rank <= r;
            rg_priority <= new_evict_priority;
        end else begin
            configured <= NOT_SELECTED;
        end

        rg_head <= tagged Invalid;
        rg_last_written <= tagged Invalid;
        rg_next_to_dequeue <= tagged Invalid;
        rg_next_pending_load <= tagged Invalid;

        if (rg_next_free matches tagged Valid .loc &&& loc.idx != 0) begin
            rg_next_free <= tagged Invalid;
            rg_current_vp_ref <= tagged Invalid;
        end
        rg_pending_token_out[0] <= tagged Invalid;
    endmethod

    method Bool is_active() = w_data_in_accept || w_token_in_accept || w_data_out_activity || w_token_out_activity;

    method Action print_stats();
        UInt#(32) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(32) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        $display("+----------------------------------------------------------");
        $display("| PMU_Static [%0d,%0d]  (%0d on-chip sets, %0d off-chip sets, %0d tiles/set)",
                 px, py, valueOf(SETS), valueOf(OFFCHIP_SETS), valueOf(FRAMES_PER_SET));
        $display("+----------------------------------------------------------");
        $display("| Lines written:    %0d  (local: %0d, offchip: %0d)",
                 cnt_lines_written, cnt_local_lines_written, cnt_offchip_lines_written);
        $display("| Lines read:       %0d  (local: %0d, offchip: %0d)",
                 cnt_lines_read, cnt_local_lines_read, cnt_offchip_lines_read);
        $display("| Tiles stored:     %0d  (onchip: %0d, offchip: %0d)",
                 cnt_tiles_stored_onchip + cnt_offchip_tiles_written,
                 cnt_tiles_stored_onchip, cnt_offchip_tiles_written);
        $display("| Tiles loaded:     %0d", cnt_tiles_loaded);
        $display("| Evictions:        %0d  (evicted tiles: %0d)", cnt_evictions, cnt_evicted_tiles_written);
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
