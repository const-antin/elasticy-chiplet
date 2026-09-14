import Types::*;
import Parameters::*;
import Configs::*;
import Vector::*;
import List::*;
import StmtFSM::*;
import FIFOF::*;

// (no debug flags used; DebugFlags.bsv include removed -- CHECKLIST [T12])
`include "src/SCU/elements/ReconfigurableIOUnit.bsv"

(* synthesize *)
module mkARLinearStopTokenTest(Empty);

    Vector#(8, UInt#(32)) out_shape_v = replicate(0);
    out_shape_v[0] = 4;
    out_shape_v[1] = 4;
    out_shape_v[2] = 1;
    out_shape_v[3] = 2;
    out_shape_v[4] = 12;

    Vector#(8, UInt#(32)) tensor_shape_v = replicate(0);
    tensor_shape_v[0] = 1;
    tensor_shape_v[1] = 4;
    tensor_shape_v[2] = 12;
    tensor_shape_v[3] = 2;

    Vector#(8, UInt#(32)) stride_v = replicate(0);
    stride_v[0] = 0;
    stride_v[1] = 24;
    stride_v[2] = 96;
    stride_v[3] = 1;
    stride_v[4] = 24;

    Maybe#(ReconfigurableIOUnitConfig) io_cfg = tagged Valid tagged Tag_AR_Linear AR_LinearCfg{
        output_idx: fromInteger(3),
        tensor_shape: tensor_shape_v,
        out_shape: out_shape_v,
        stride: stride_v,
        transposed: True,
        file_path_id: fromInteger(3),
        ragged: replicate(False), ragged_file_path_id: -1,
        ragged_file_path_id: -1
    };

    Bit#(4) stage_position = 3;
    let ar_linear <- mkAR_Linear(stage_position);

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain if (!done);
        if (ar_linear.send_data.dataout() matches tagged Valid .msg) begin
            ChannelMessage cm = unpack(msg);
            if (cm.body matches tagged Tag_Data .inner_tuple) begin
                let {inner_data, st, end_token, t_st} = inner_tuple;
                let tc = tile_count + 1;
                tile_count <= tc;
                $display("[Tile %0d] st=%0d end=%0d", tc, st, end_token);
                if (end_token == 1) done <= True;
            end
            ar_linear.send_data.ack();
        end
    endrule

    mkAutoFSM(seq
        action
            let _ <- ar_linear.set_new_config(io_cfg, StreamID{ id: 1, compute_type: ComputeType_IO });
        endaction
        action
        endaction
        await(done);
        action
            $display("Total tiles emitted: %0d (expected 384)", tile_count);
            $finish(0);
        endaction
    endseq);
endmodule
