import UnifiedMeta::*;
import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import CommPSGDatapath::*;

// Verifies stop-token-triggered zero-padding ragged Reduce mode (`stop_rank > 0`)
// in UnifiedMeta — NO ctr_max count stream and NO trigger lane!
// - C = 4 chunks, S_f = 2 physical tile fold (num_contexts = 8, stop_rank = 3).
// - Back-to-back ragged sequences: N = (1, 17, 33, 4, 2) logical blocks
//   (2, 34, 66, 8, 4 physical tiles = 114 total), where ONLY the last physical
//   tile of each sequence carries `st = 3 >= stop_rank` (and all other tiles
//   carry `st = 0` or `st = 1` for physical tile boundaries, with zero payload
//   so we also prove UnifiedMeta never misinterprets payload 0 as trip_count==0!).
// - Independent backpressure on primary (lane 0) and final (lane 1), exercising
//   partial dual-issue stalls.
// - Asserts t_st == 0 on every tile, exact per-final values in deterministic order,
//   exact primary & final counts, and clean EndToken drainage.
(* synthesize *)
module mkRaggedEmitFinalSelectTest(Empty);
    let sel <- mkUnifiedMeta(0);
    Vector#(16, Reg#(ChannelMessageBits)) feedback_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) feedback <- mkCommFIFOWithStorage(feedback_storage);
    Vector#(16, Reg#(ChannelMessageBits)) ref_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) ref_q <- mkCommFIFOWithStorage(ref_storage);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) primary_count <- mkReg(0);
    Reg#(UInt#(32)) final_count <- mkReg(0);
    Reg#(UInt#(32)) primary_ends <- mkReg(0);
    Reg#(UInt#(32)) final_ends <- mkReg(0);
    Reg#(UInt#(8)) seq_idx <- mkReg(0);
    Reg#(UInt#(16)) tile_in_seq <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    StreamID sid = StreamID { id: 29, compute_type: ComputeType_PMU };

    // Physical tile counts for N = (1, 17, 33, 4, 2) with S_f = 2:
    function UInt#(16) tilesForSeq(UInt#(8) idx);
        case (idx)
            0: return 2;
            1: return 34;
            2: return 66;
            3: return 8;
            default: return 4;
        endcase
    endfunction

    // Expected final values (40 total = 5 sequences * 8 contexts) in exact
    // deterministic emission order:
    //   Seq 0 (N=1):  2 fb finals (1,1), 6 empty init (0,0,0,0,0,0)
    //   Seq 1 (N=17): 6 fb finals from round 3 (4*6), 2 fb finals from round 4 (5*2)
    //   Seq 2 (N=33): 6 fb finals from round 7 (8*6), 2 fb finals from round 8 (9*2)
    //   Seq 3 (N=4):  8 fb finals from round 0 (1*8)
    //   Seq 4 (N=2):  4 fb finals (1*4), 4 empty init (0*4)
    function UInt#(16) expectedFinal(UInt#(32) idx);
        UInt#(32) inv = idx / 8;
        UInt#(32) pos = idx % 8;
        if (inv == 0) return pos < 2 ? 1 : 0;
        else if (inv == 1) return pos < 6 ? 4 : 5;
        else if (inv == 2) return pos < 6 ? 8 : 9;
        else if (inv == 3) return 1;
        else return pos < 4 ? 1 : 0;
    endfunction

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout(cycle > 4000);
        $display("FAIL timeout primary=%0d finals=%0d p_ends=%0d f_ends=%0d",
                 primary_count, final_count, primary_ends, final_ends);
        $finish(1);
    endrule

    rule setup(!configured);
        sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
            autonomous: False,
            invocation_count: 0,
            trip_count: 0,
            trigger_input_idx: 0,
            ctr_max_input_idx: 2,
            feedback_input_idx: 1,
            output_idx: 0,
            init_data: 0,
            init_st: 0,
            init_t_st: 0,
            num_contexts: 8,
            index_output_idx: tagged Valid 1,
            emit_final: True,
            stop_rank: 3
        }, sid);
        configured <= True;
    endrule

    // Enqueue 114 data tiles with stop tokens (st=3 on last physical tile of
    // each sequence, st=1 on interior logical-block boundaries, st=0 otherwise)
    // followed by EndToken — ZERO ctr_max integer counts anywhere!
    rule enqueue_ref(configured && seq_idx <= 5 && ref_q.notFull);
        if (seq_idx < 5) begin
            UInt#(16) tot = tilesForSeq(seq_idx);
            Bool seq_last = (tile_in_seq + 1 == tot);
            StopToken st = seq_last ? 3 : ((tile_in_seq % 2 == 1) ? 1 : 0);
            Tile t_zero = unpack(0);
            ref_q.enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t_zero, st, 0),
                id: GlobalPortID { sid: sid, pid: 2 }
            }));
            if (seq_last) begin
                seq_idx <= seq_idx + 1;
                tile_in_seq <= 0;
            end else begin
                tile_in_seq <= tile_in_seq + 1;
            end
        end else begin
            ref_q.enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: GlobalPortID { sid: sid, pid: 2 }
            }));
            seq_idx <= seq_idx + 1;
        end
    endrule

    rule feed_fb(feedback.notEmpty); sel.recv[1].datain(feedback.first); endrule
    rule retire_fb(feedback.notEmpty && sel.recv[1].accept); feedback.deq; endrule

    rule feed_ref(ref_q.notEmpty); sel.recv[2].datain(ref_q.first); endrule
    rule retire_ref(ref_q.notEmpty && sel.recv[2].accept); ref_q.deq; endrule

    // Asymmetric backpressure on both output lanes.
    Bool primary_ready = cycle % 3 != 0;
    Bool final_ready = cycle > 15 && cycle % 4 != 0;

    rule receive_primary(configured && primary_ready && feedback.notFull &&& sel.send[0].dataout matches tagged Valid .bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_Data {.data, .st, .tst}) begin
            if (tst != 0) begin
                $display("FAIL stop-token Select bumped t_st=%0d on primary %0d", tst, primary_count);
                $finish(1);
            end
            UInt#(16) s = 0;
            if (data matches tagged Tag_Tile .t) s = unpack(truncate(pack(t)));
            UInt#(16) next_s = s + 1;
            Tile next_t = unpack(zeroExtend(pack(next_s)));
            feedback.enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile next_t, st, 0),
                id: m.id
            }));
            primary_count <= primary_count + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            feedback.enq(bits);
            primary_ends <= primary_ends + 1;
        end
        sel.send[0].ack;
    endrule

    rule receive_final(configured && final_ready &&& sel.send[1].dataout matches tagged Valid .bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_Data {.data, .st, .tst}) begin
            UInt#(16) s = 0;
            if (data matches tagged Tag_Tile .t) s = unpack(truncate(pack(t)));
            UInt#(16) exp = expectedFinal(final_count);
            if (s != exp) begin
                $display("FAIL stop-token final[%0d] got=%0d exp=%0d", final_count, s, exp);
                $finish(1);
            end
            if (tst != 0) begin
                $display("FAIL stop-token non-zero t_st=%0d on final %0d", tst, final_count);
                $finish(1);
            end
            final_count <= final_count + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            final_ends <= final_ends + 1;
        end
        sel.send[1].ack;
    endrule

    rule done(configured && primary_ends == 1 && final_ends == 1 && sel.all_outputs_end_token_dequeued());
        if (primary_count != 114 || final_count != 40) begin
            $display("FAIL counts primary=%0d (exp 114) finals=%0d (exp 40)", primary_count, final_count);
            $finish(1);
        end
        $display("PASS stop-token Select C=4 S_f=2 lengths=(1,17,33,4,2) primary=%0d finals=%0d t_st=0 cycles=%0d",
                 primary_count, final_count, cycle);
        $finish(0);
    endrule
endmodule
