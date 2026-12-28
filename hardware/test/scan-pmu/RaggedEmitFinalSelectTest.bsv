import UnifiedMeta::*;
import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import CommPSGDatapath::*;

// Verifies zero-padding ragged Reduce mode (`ragged_tile_fold > 0`) in UnifiedMeta:
// - C = 4 chunks, S_f = 2 physical tile fold (num_contexts = 8, ragged_tile_fold = 2).
// - Back-to-back ragged invocations: N = (1, 17, 33, 4, 2) covering:
//     * N = 1 < C  (2 feedback finals + 6 empty-chunk init finals)
//     * N = 17 > C, N % C = 1 (6 finals of depth 4, then 2 finals of depth 5)
//     * N = 33 > C, N % C = 1 (6 finals of depth 8, then 2 finals of depth 9)
//     * N = 4 == C (8 finals of depth 1)
//     * N = 2 < C  (4 feedback finals of depth 1 + 4 empty-chunk init finals of 0)
// - Independent backpressure on primary (lane 0) and final (lane 1), exercising
//   partial dual-issue stalls.
// - Asserts t_st == 0 on every tile, exact per-final values in deterministic order,
//   exact primary & final counts, and clean EndToken drainage.
(* synthesize *)
module mkRaggedEmitFinalSelectTest(Empty);
    let sel <- mkUnifiedMeta(0);
    Vector#(16, Reg#(ChannelMessageBits)) feedback_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) feedback <- mkCommFIFOWithStorage(feedback_storage);
    Vector#(8, Reg#(ChannelMessageBits)) ctr_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) ctr_q <- mkCommFIFOWithStorage(ctr_storage);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) primary_count <- mkReg(0);
    Reg#(UInt#(32)) final_count <- mkReg(0);
    Reg#(UInt#(32)) primary_ends <- mkReg(0);
    Reg#(UInt#(32)) final_ends <- mkReg(0);
    Reg#(UInt#(8)) feed_idx <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    StreamID sid = StreamID { id: 29, compute_type: ComputeType_PMU };

    function UInt#(16) lengthFor(UInt#(8) idx);
        case (idx)
            0: return 1;
            1: return 17;
            2: return 33;
            3: return 4;
            default: return 2;
        endcase
    endfunction

    // Expected final values (40 total = 5 invocations * 8 contexts) in exact
    // deterministic emission order:
    //   Inv 0 (N=1):  2 fb finals (1,1), 6 empty init (0,0,0,0,0,0)
    //   Inv 1 (N=17): 6 fb finals from round 3 (4*6), 2 fb finals from round 4 (5*2)
    //   Inv 2 (N=33): 6 fb finals from round 7 (8*6), 2 fb finals from round 8 (9*2)
    //   Inv 3 (N=4):  8 fb finals from round 0 (1*8)
    //   Inv 4 (N=2):  4 fb finals (1*4), 4 empty init (0*4)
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
            ragged_tile_fold: 2
        }, sid);
        configured <= True;
    endrule

    // Enqueue 5 invocations + EndToken onto ctr_max (lane 2; trigger lane unused in ragged mode).
    rule enqueue_controls(configured && feed_idx <= 5 && ctr_q.notFull);
        if (feed_idx < 5) begin
            Tile t_ctr = unpack(zeroExtend(pack(lengthFor(feed_idx))));
            ctr_q.enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t_ctr, 0, 0),
                id: GlobalPortID { sid: sid, pid: 2 }
            }));
        end else begin
            ctr_q.enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: GlobalPortID { sid: sid, pid: 2 }
            }));
        end
        feed_idx <= feed_idx + 1;
    endrule

    rule feed_fb(feedback.notEmpty); sel.recv[1].datain(feedback.first); endrule
    rule retire_fb(feedback.notEmpty && sel.recv[1].accept); feedback.deq; endrule

    rule feed_ctr(ctr_q.notEmpty); sel.recv[2].datain(ctr_q.first); endrule
    rule retire_ctr(ctr_q.notEmpty && sel.recv[2].accept); ctr_q.deq; endrule

    // Asymmetric backpressure on both output lanes.
    Bool primary_ready = cycle % 3 != 0;
    Bool final_ready = cycle > 15 && cycle % 4 != 0;

    rule receive_primary(configured && primary_ready && feedback.notFull &&& sel.send[0].dataout matches tagged Valid .bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_Data {.data, .st, .tst}) begin
            if (tst != 0) begin
                $display("FAIL ragged emit_final bumped t_st=%0d on primary %0d", tst, primary_count);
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
                $display("FAIL ragged final[%0d] got=%0d exp=%0d", final_count, s, exp);
                $finish(1);
            end
            if (tst != 0) begin
                $display("FAIL ragged non-zero t_st=%0d on final %0d", tst, final_count);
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
        $display("PASS ragged emit_final Select C=4 S_f=2 lengths=(1,17,33,4,2) primary=%0d finals=%0d t_st=0 cycles=%0d",
                 primary_count, final_count, cycle);
        $finish(0);
    endrule
endmodule
