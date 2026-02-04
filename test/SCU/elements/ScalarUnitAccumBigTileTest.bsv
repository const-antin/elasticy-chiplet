import Operation::*;
import Types::*;
import Vector::*;
import FShow::*;
import FIFO::*;
import TestBase::*;
import ALU::*;
import Connectable::*;
import CommitIfc::*;
import GetPut::*;
import Parameters::*;
import Configs::*;

`include "src/SCU/Operators/AccumBigTile.bsv"
`include "src/SCU/elements/ReconfigurableScalarUnit.bsv"

function StopToken state_to_st(Int#(32) i);
    StopToken t;
    if (i == 0) begin t = 0; end
    else if (i == 1) begin t = 1; end
    else if (i == 2) begin t = 0; end 
    else if (i == 3) begin t = 2; end
    else if (i == 4) begin t = 0; end
    else if (i == 5) begin t = 1; end
    else if (i == 6) begin t = 0; end
    else if (i == 7) begin t = 2; end
    else if (i == 8) begin t = 0; end
    else if (i == 9) begin t = 1; end
    else if (i == 10) begin t = 0; end
    else if (i == 11) begin t = 2; end
    else if (i == 12) begin t = 0; end
    else if (i == 13) begin t = 1; end
    else if (i == 14) begin t = 0; end
    else begin t = 3; end
    return t;
endfunction

function StopToken state_to_output_st(Int#(32) i);
    StopToken t;
    if (i == 0) begin t = 0; end
    else if (i == 1) begin t = 1; end
    else if (i == 2) begin t = 0; end
    else begin t = 2; end
    return t;
endfunction

module mkAccumBigTileTest(Test);
    let accum_rank = 3;
    let alu <- mkALU();

    let inputs <- replicateM(mkFIFOF());
    let outputs <- replicateM(mkFIFOF());

    let input_ext = inputs[0];
    let output_ext = outputs[0];
    let input_pmu = inputs[1];
    let output_pmu = outputs[1];

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_CU }, pid: 0 });

    let unit <- mkReconfigurableComputeUnit(
        inputs,
        outputs,
        my_id,
        0
    );
    FIFO#(ChannelMessage) sized_fifo <- mkSizedFIFO(128);

    Reg#(Int#(32)) state <- mkReg(0);
    Reg#(Int#(32)) drained <- mkReg(0);

    rule ext_to_buf;
        let k <- toGet(outputs[1]).get();
        sized_fifo.enq(k);
    endrule 

    rule buf_to_ext;
        let k <- toGet(sized_fifo).get();
        inputs[1].enq(k);
    endrule    


    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) set_state <- mkReg(False);

    rule configure if (!configured);
        Maybe#(ReconfigurableComputeUnitConfig) cfg = tagged Valid tagged Tag_AccumBigTile AccumulateBigTileConfig {
            rank: accum_rank,
            opc: ADD_BF16,
            input_idx: 0,
            partial_input_idx: 1,
            partial_output_idx: 1,
            output_idx: 0
        };
        let state <- unit.set_new_config(cfg);
        configured <= True;
    endrule

    rule set_state_accum if (!set_state && configured);
        unit.set_default_config();
        set_state <= True;
    endrule

    for (Int#(32) i = 0; i < 16; i = i + 1) begin 
        rule send (state == i);
            let tile = Tag_Tile(1);
            input_ext.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tile, state_to_st(i), 0, 0), id: GlobalPortID{ sid: StreamID{ id: 0, compute_type: ComputeType_CU }, pid: 0 }});
            state <= state + 1;
        endrule
    end

    rule connect_accum_to_buf;
        let k <- toGet(output_pmu).get();
        sized_fifo.enq(k);
    endrule

    rule connect_partial_to_accum;
        let k <- toGet(sized_fifo).get();
        $display("connect_partial_to_accum: ", fshow(k));
        input_pmu.enq(k);
    endrule

    rule drain;
        ChannelMessage k <- toGet(output_ext).get();
        
        if (tpl_1(k.body.Tag_Inner).Tag_Tile != 4 || tpl_2(k.body.Tag_Inner) != state_to_output_st(drained)) begin
            $display("FAIL: %s", fshow(k));
            $display("Expected st: %d", state_to_output_st(drained));
            test_failure_with_code(1);
        end
        $display("drained: %d (Tile ", drained, fshow(k), ")");
        drained <= drained + 1;
    endrule

    rule finish;
        if (drained == 4) begin
            $display("SUCCESS");
            test_success();
        end
    endrule
endmodule