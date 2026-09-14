import Types::*;
import Parameters::*;
import Vector::*;
import Configs::*;
import CommitIfc::*;
import BinaryMap::*;

// Check scan closure propagation separately from opaque timing arithmetic.
function Tile keepLeft(Tile a, Tile b, Opcode opc);
    return a;
endfunction

(* synthesize *)
module mkBinaryMapLogicalBoundaryTest(Empty);
    let dut <- mkBinaryMap(keepLeft, 0);
    Reg#(UInt#(8)) cycle <- mkReg(0);
    Reg#(UInt#(3)) mode <- mkReg(0);
    Reg#(UInt#(3)) step <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    let gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 100) $fatal(1, "BinaryMap boundary test timed out");
    endrule

    rule configure (!configured && mode < 3);
        dut.set_new_config_raw(tagged Valid BinaryMapConfig {
            input_idx: cons(0, cons(1, nil)), output_idx: 0, opc: ADD_BF16,
            tokens_from_input_1: mode == 0,
            skip_stop_token_check: mode == 2
        });
        configured <= True;
        step <= 0;
    endrule

    rule drive (configured);
        ChannelMessage left = ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 42, 1, mode == 0 ? 2 : 1), id: gid };
        ChannelMessage right = ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 17, mode == 1 ? 1 : 3, mode == 0 ? 1 : 3), id: gid };
        if (step == 3) begin
            left.body = tagged Tag_EndToken;
            right.body = tagged Tag_EndToken;
        end
        dut.recv[0].datain(pack(left));
        dut.recv[1].datain(pack(right));
    endrule

    rule check (configured);
        if (dut.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (step == 3) begin
                if (!(msg.body matches tagged Tag_EndToken ? True : False))
                    $fatal(1, "Expected standalone end token");
                dut.send.ack();
                configured <= False;
                mode <= mode + 1;
            end else begin
                if (msg.body matches tagged Tag_Data {.d, .st, .t_st}) begin
                    StopToken expected_st = mode == 0 ? 3 : 1;
                    TileSt expected_t_st = mode == 0 ? 2 : 1;
                    if (st != expected_st || t_st != expected_t_st)
                        $fatal(1, "Boundary lost: mode=%0d st=%0d t_st=%0d expected=%0d/%0d", mode, st, t_st, expected_st, expected_t_st);
                end else $fatal(1, "Expected data");
                // Hold the same output under backpressure before accepting it.
                if (step == 2) dut.send.ack();
                step <= step + 1;
            end
        end
    endrule

    rule finish (!configured && mode == 3);
        if (!dut.all_outputs_end_token_dequeued()) $fatal(1, "End token was not acknowledged");
        $display("PASS: scan boundary, strict zip, side-stream zip, backpressure, and end token");
        $finish(0);
    endrule
endmodule
