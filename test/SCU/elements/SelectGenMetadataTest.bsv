import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;

// Run from test/SCU/elements/selectgen_metadata (the fixture is 99.hex).
(* synthesize *)
module mkSelectGenMetadataTest(Empty);
    let reader <- mkSelectGen(0);
    Reg#(UInt#(8)) cycle <- mkReg(0);
    Reg#(UInt#(3)) count <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    Vector#(3, UInt#(32)) expected = cons(6, cons(7, cons(14, nil)));
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 200) $fatal(1, "SelectGen metadata reader timed out");
    endrule
    rule configure (cycle == 0);
        Vector#(8, UInt#(32)) shape = replicate(0);
        shape[0] = 3;
        shape[1] = 1;
        shape[2] = 1;
        reader.set_new_config(tagged Valid tagged Tag_SelectGen SelectGenCfg {
            output_idx: 0, tensor_shape: shape, file_path_id: 99 },
            StreamID {id: 0, compute_type: ComputeType_IO});
    endrule
    rule drain (cycle > 10 && cycle % 2 == 0 && !ended);
        if (reader.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {.data, .st, .t_st}) begin
                if (data matches tagged Tag_Tile .value) begin
                    if (count >= 3 || value != zeroExtend(pack(expected[count])))
                        $fatal(1, "SelectGen corrupted numeric metadata at record %0d: %h", count, value);
                    if (st != (count == 2 ? 3 : 2) || t_st != 0)
                        $fatal(1, "SelectGen metadata boundary mismatch");
                    count <= count + 1;
                end else $fatal(1, "Expected numeric tile");
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (count != 3) $fatal(1, "SelectGen ended before all records");
                ended <= True;
            end else $fatal(1, "Unexpected reader message");
            reader.send.ack();
        end
    endrule
    rule finish (ended);
        if (!reader.all_outputs_end_token_dequeued()) $fatal(1, "Reader end not acknowledged");
        $display("PASS: unified SelectGen reader preserves numeric metadata and boundaries");
        $finish(0);
    endrule
endmodule
