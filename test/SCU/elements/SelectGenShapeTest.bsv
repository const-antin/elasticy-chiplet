import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;

// Run from test/SCU/elements/selectgen_metadata.
(* synthesize *)
module mkSelectGenShapeTest(Empty);
    let reader <- mkSelectGen(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(UInt#(3)) count <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Vector#(3, UInt#(32)) expected = cons(6, cons(7, cons(14, nil)));
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 1000) $fatal(1, "SelectGen shape test timed out");
    endrule
    rule configure (!configured && phase < 3);
        Vector#(8, UInt#(32)) shape = replicate(0);
        if (phase == 0) begin shape[0] = 1; shape[1] = 6; end
        if (phase == 1) begin shape[0] = 2; shape[1] = 3; end
        if (phase == 2) begin shape[0] = 6; shape[1] = 1; shape[2] = 1; end
        reader.set_new_config(tagged Valid tagged Tag_SelectGen SelectGenCfg {
            output_idx: 0, tensor_shape: shape, file_path_id: 100 },
            StreamID {id: 0, compute_type: ComputeType_IO});
        configured <= True;
        count <= 0;
    endrule
    rule drain (configured && cycle % 3 == 0);
        if (reader.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {.data, .st, .t_st}) begin
                StopToken expected_st = 0;
                if (phase == 0) expected_st = count == 5 ? 2 : 0;
                if (phase == 1) expected_st = count == 5 ? 2 : (count == 2 ? 1 : 0);
                if (phase == 2) expected_st = count == 5 ? 3 : 2;
                if (data matches tagged Tag_Tile .value) begin
                    if (count >= 6 || value != zeroExtend(pack(expected[count % 3])))
                        $fatal(1, "SelectGen value mismatch phase=%0d record=%0d", phase, count);
                end else $fatal(1, "Expected numeric tile");
                if (st != expected_st || t_st != 0)
                    $fatal(1, "SelectGen shape mismatch phase=%0d record=%0d st=%0d expected=%0d", phase, count, st, expected_st);
                count <= count + 1;
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (count != 6) $fatal(1, "SelectGen ended early");
                configured <= False;
                phase <= phase + 1;
            end else $fatal(1, "Unexpected reader message");
            reader.send.ack();
        end
    endrule
    rule finish (phase == 3);
        if (!reader.all_outputs_end_token_dequeued()) $fatal(1, "Reader end not acknowledged");
        $display("PASS: SelectGen scalar, multidimensional, and physical-tile shapes under backpressure");
        $finish(0);
    endrule
endmodule
