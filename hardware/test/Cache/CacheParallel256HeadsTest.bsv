import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;
import CacheTypes::*;
import CacheImports::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import ClientServer::*;
import AXI4_Types::*;
import Semi_FIFOF::*;
interface RingAXITrack;
    method Bool idle();
    method Tuple4#(UInt#(32),UInt#(32),UInt#(32),UInt#(32)) counters();
endinterface
module mkRingAXITrack#(AXI4_M_IFC#(wi,wa,wd,wu) m,AXI4_S_IFC#(wi,wa,wd,wu) s)(RingAXITrack);
    Reg#(UInt#(32)) ar<-mkReg(0);
    Reg#(UInt#(32)) r<-mkReg(0);
    Reg#(UInt#(32)) aw<-mkReg(0);
    Reg#(UInt#(32)) b<-mkReg(0);
    PulseWire activity<-mkPulseWire;
    rule read_address;s.i_AR.enq(m.o_AR.first);m.o_AR.deq;ar<=ar+1;activity.send;endrule
    rule read_data;
        let x=s.o_R.first;m.i_R.enq(x);s.o_R.deq;
        if(x.rlast) r<=r+1;activity.send;
    endrule
    rule write_address;s.i_AW.enq(m.o_AW.first);m.o_AW.deq;aw<=aw+1;activity.send;endrule
    rule write_data;s.i_W.enq(m.o_W.first);m.o_W.deq;activity.send;endrule
    rule write_response;m.i_B.enq(s.o_B.first);s.o_B.deq;b<=b+1;activity.send;endrule
    method Bool idle=ar==r && aw==b && !activity;
    method counters=tuple4(ar,r,aw,b);
endmodule

// Same address decomposition and genuine PMU/L1/L2/off-chip payload path.


// Qualify256 head indexes, full physical256x16 matrix, four4-column chunks, stops and End.
// Periodic output holds exercise backpressure across the full 256-row group.

typedef 4096 TOTAL_TILES;

// The wrapper explicitly tests each selected FIFO's notEmpty. An implicit
// first() guard would require all four input lanes to be nonempty after its
// dynamic-port loop is elaborated, including the unused lanes. Keep enqueue
// and dequeue bounded; only first is unconditional, as in native UG fixtures.
module mkInputQueue(FIFOF#(t)) provisos(Bits#(t, width));
    FIFOF#(t) q <- mkUGSizedFIFOF(2);
    method Action enq(t x) if (q.notFull); q.enq(x); endmethod
    method Action deq() if (q.notEmpty); q.deq; endmethod
    method t first() = q.first;
    method Bool notEmpty() = q.notEmpty;
    method Bool notFull() = q.notFull;
    method Action clear(); q.clear; endmethod
endmodule

module mkCacheParallel256HeadsTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkInputQueue);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, replicate(False));

    Bit#(4) bankConfig=0;
    Bit#(8) missConfig=0;
    L2Cache#(8,8,32,2,1) l2 <- mkBankedL2Cache(bankConfig,missConfig,4);
    OffChipMemory#(65536,8,8,4194304) memory <- mkOffChipMemory;
    Reg#(UInt#(32)) requests <- mkReg(0);
    Reg#(UInt#(32)) responses <- mkReg(0);
    rule to_l2;let req <- rmu.toL2.request.get;l2.fromL1[0].request.put(req);requests<=requests+1;endrule
    rule from_l2;let rsp <- l2.fromL1[0].response.get;rmu.toL2.response.put(rsp);responses<=responses+1;endrule
    RingAXITrack data_axi <- mkRingAXITrack(l2.toOffChip_Data,memory.axi_data);
    RingAXITrack meta_axi <- mkRingAXITrack(l2.toOffChip_Meta,memory.axi_meta);
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 4096,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 4,
            m: 1,
            rows_per_mgroup: 256,
            cols_per_chunk: 4,
            mode: Linear_To_Blocked
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    UInt#(32) offchip_reads = tpl_1(data_axi.counters);
    UInt#(32) offchip_writes = tpl_3(data_axi.counters);
    rule grant_backing_credits;
        Bool allowed = cycle_ctr % 7 != 0;
        rmu.offchip_read_credit_grant(allowed && rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(allowed && rmu.offchip_write_credit_wanted);
        l2.offchip_read_credit_grant(allowed);
        l2.offchip_write_credit_grant(allowed);
    endrule

    // Input physical st=1 at row boundaries, final st=5 for authored [1,1,1] outer stream.
    function StopToken input_st(UInt#(32) i);
        UInt#(32) col = i % 16;
        UInt#(32) row = i / 16;
        StopToken result = (col == 15 && row == 255) ? 5 :
                           (col == 15)             ? 1 : 0;
        return result;
    endfunction

    // Four column chunks, each containing all256 rows.
    function UInt#(32) expected_idx(UInt#(32) i);
        UInt#(32) chunk = i / 1024;
        UInt#(32) row = (i % 1024) / 4;
        UInt#(32) col = i % 4;
        return row * 16 + chunk * 4 + col;
    endfunction

    function StopToken expected_st(UInt#(32) i);
        if (i == 4095) return 7;
        else if (i % 1024 == 1023) return 2;
        else if (i % 4 == 3) return 1;
        else return 0;
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) refs_returned <- mkReg(0);
    Reg#(UInt#(32)) ref_ends <- mkReg(0);
    FIFOF#(ChannelMessageBits) ref_loop <- mkFIFOF;

    rule drain_data (out_fifos[1].notEmpty && !done && cycle_ctr % 5 != 0);
        if (saw_end) $fatal(1, "Unexpected output after final End");
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = expected_idx(tile_count);
            StopToken exp_st = expected_st(tile_count);

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d)%s%s",
                     cycle_ctr, tile_count, idx, st, exp_idx, exp_st,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH" : "");

            if (idx != exp_idx || st != exp_st)
                fail_count <= fail_count + 1;

            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cc %0d] OUT: STANDALONE END TOKEN (after %0d tiles so far)", cycle_ctr, tile_count);
            saw_end <= True;
            end_after_tile_count <= tile_count;
        end else begin
            $fatal(1, "Unexpected non-tile data output");
        end
    endrule

    // Non-passthrough storage exposes references; a consumer must return
    // each reference to initiate replay and release its backing allocation.
    rule capture_ref (out_fifos[0].notEmpty);
        ref_loop.enq(out_fifos[0].first);
        out_fifos[0].deq;
    endrule
    rule return_ref (ref_loop.notEmpty && cycle_ctr % 11 != 0);
        ChannelMessage cm = unpack(ref_loop.first);
        ref_loop.deq;
        if (ref_ends != 0) $fatal(1, "Reference after final reference End");
        if (cm.body matches tagged Tag_Data {.d, .st, .t_st}
            &&& d matches tagged Tag_Ref .r) begin
            cm.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(tpl_1(r), True), st, t_st);
            in_fifos[1].enq(pack(cm));
            refs_returned <= refs_returned + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            in_fifos[1].enq(pack(cm));
            ref_ends <= ref_ends + 1;
        end else begin
            $fatal(1, "Unexpected non-reference token output");
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Parallel L2B Test (256 heads,16 cols) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(gen_idx, input_st(gen_idx))));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, valueOf(TOTAL_TILES));

        // Standalone end-of-stream marker, strictly after every real tile.
        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cc %0d] Fed standalone end token", cycle_ctr);
        endaction

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 1000000)
            noAction;
        while (!saw_end && cycle_ctr < 1000000)
            noAction;

        delay(256);
        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Backing reads=%0d writes=%0d requests=%0d responses=%0d", offchip_reads, offchip_writes,requests,responses);
            if(requests != responses || !data_axi.idle || !meta_axi.idle) $fatal(1,"Cache backing did not drain");
            $display("Replayed refs=%0d reference Ends=%0d", refs_returned, ref_ends);
            if (refs_returned == 0 || ref_ends != 1) $fatal(1, "Incomplete reference replay");
            if (offchip_reads == 0 || offchip_writes == 0) $fatal(1, "Expected real backing spill/replay traffic");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Failures:       %0d", fail_count);
            $display("End token seen: %0d, after tile count %0d (expect %0d)",
                     saw_end, end_after_tile_count, valueOf(TOTAL_TILES));
            if (tile_count == fromInteger(valueOf(TOTAL_TILES)) && fail_count == 0
                && saw_end && end_after_tile_count == fromInteger(valueOf(TOTAL_TILES)))
                $display("PASS PMUParallel256Heads tiles=4096 origin/st/End/quiet256/backpressure");
            else if (tile_count < fromInteger(valueOf(TOTAL_TILES)) || !saw_end)
                $fatal(1,"FAILED: timeout");
            else if (end_after_tile_count != fromInteger(valueOf(TOTAL_TILES)))
                $fatal(1,"FAILED: end token arrived early, after only %0d of %0d tiles",
                         end_after_tile_count, valueOf(TOTAL_TILES));
            else
                $fatal(1,"FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 1000000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d inputs=%0d refs=%0d refEnds=%0d backingR=%0d backingW=%0d", cycle_ctr, tile_count, gen_idx, refs_returned, ref_ends, offchip_reads, offchip_writes);
        $finish(1);
    endrule
endmodule
