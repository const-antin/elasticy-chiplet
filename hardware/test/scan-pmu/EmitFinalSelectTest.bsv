import UnifiedMeta::*;
import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import CommPSGDatapath::*;

// Verifies t_st-free Select emit_final mode in UnifiedMeta:
// - Secondary output port (lane 1) emits each context's final feedback tile
//   instead of discarding it (no TakeLast needed).
// - Primary output port (lane 0) never bumps t_st (t_st stays 0 on every step).
// - Both lanes emit EndToken cleanly after all contexts drain.
(* synthesize *)
module mkEmitFinalSelectTest(Empty);
    let sel <- mkUnifiedMeta(0);
    Vector#(8, Reg#(ChannelMessageBits)) feedback_storage <- replicateM(mkRegU);
    FIFOF#(ChannelMessageBits) feedback <- mkCommFIFOWithStorage(feedback_storage);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) primary_count <- mkReg(0);
    Reg#(UInt#(32)) final_count <- mkReg(0);
    Reg#(UInt#(32)) primary_ends <- mkReg(0);
    Reg#(UInt#(32)) final_ends <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    StreamID sid = StreamID { id: 23, compute_type: ComputeType_PMU };

    // 2 interleaved contexts, 4 invocations total (2 per context), trip_count = 3.
    // Primary emits 4 * 3 = 12 tiles (t_st == 0 on every tile).
    // Final emits 4 tiles (the final feedback value of each invocation).
    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout(cycle > 2000);
        $display("FAIL timeout primary=%0d finals=%0d p_ends=%0d f_ends=%0d",
                 primary_count, final_count, primary_ends, final_ends);
        $finish(1);
    endrule

    rule setup(!configured);
        sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
            autonomous: True,
            invocation_count: 4,
            trip_count: 3,
            trigger_input_idx: 0,
            ctr_max_input_idx: 2,
            feedback_input_idx: 1,
            output_idx: 0,
            init_data: 0,
            init_st: 0,
            init_t_st: 0,
            num_contexts: 2,
            index_output_idx: tagged Valid 1,
            emit_final: True, ragged_tile_fold: 0
        }, sid);
        configured <= True;
    endrule

    rule feed(feedback.notEmpty);
        sel.recv[1].datain(feedback.first);
    endrule

    rule retire(feedback.notEmpty && sel.recv[1].accept);
        feedback.deq;
    endrule

    // Primary lane (0): fold `state + 1` and send back to feedback FIFO.
    // Assert t_st is NEVER bumped (remains 0 on all steps including last step).
    // Stall the two lanes independently, including dual offers where one
    // acknowledgement has already arrived. The final must remain pending.
    Bool primary_ready = cycle % 3 != 0;
    Bool final_ready = cycle > 20 && cycle % 5 == 0;
    rule receive_primary(configured && primary_ready && feedback.notFull &&& sel.send[0].dataout matches tagged Valid .bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_Data {.data, .st, .tst}) begin
            if (tst != 0) begin
                $display("FAIL emit_final bumped t_st to %0d on primary step %0d", tst, primary_count);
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

    // Final lane (1): receive only the 4 final folded values (each must equal 3).
    rule receive_final(configured && final_ready &&& sel.send[1].dataout matches tagged Valid .bits);
        ChannelMessage m = unpack(bits);
        if (m.body matches tagged Tag_Data {.data, .st, .tst}) begin
            UInt#(16) s = 0;
            if (data matches tagged Tag_Tile .t) s = unpack(truncate(pack(t)));
            if (s != 3) begin
                $display("FAIL emit_final expected final=3 got %0d (idx=%0d)", s, final_count);
                $finish(1);
            end
            if (tst != 0) begin
                $display("FAIL emit_final non-zero t_st=%0d on final lane", tst);
                $finish(1);
            end
            final_count <= final_count + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            final_ends <= final_ends + 1;
        end
        sel.send[1].ack;
    endrule

    rule done(configured && primary_ends == 1 && final_ends == 1 && sel.all_outputs_end_token_dequeued());
        if (primary_count != 12 || final_count != 4) begin
            $display("FAIL counts primary=%0d (exp 12) finals=%0d (exp 4)", primary_count, final_count);
            $finish(1);
        end
        $display("PASS emit_final Select C=2 K=4 N=3 primary=%0d finals=%0d t_st=0 cycles=%0d",
                 primary_count, final_count, cycle);
        $finish(0);
    endrule
endmodule
