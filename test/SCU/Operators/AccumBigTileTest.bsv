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

    FIFOF#(ChannelMessage) input_ext <- mkFIFOF();
    FIFOF#(ChannelMessage) input_pmu <- mkFIFOF();
    FIFOF#(ChannelMessage) output_ext <- mkFIFOF();
    FIFOF#(ChannelMessage) output_pmu <- mkFIFOF();

    let accum <- mkAccumBigTile(alu.compute_binary, accum_rank);
    FIFO#(ChannelMessage) sized_fifo <- mkSizedFIFO(128);

    Reg#(Int#(32)) state <- mkReg(0);
    Reg#(Int#(32)) drained <- mkReg(0);

    mkConnection(input_ext, accum.recv_from_ext);
    mkConnection(input_pmu, accum.recv_from_pmu);
    
    rule drain_ext if (accum.send_to_ext.dataout() matches tagged Valid .msg);
        output_ext.enq(msg);
        accum.send_to_ext.ack();
    endrule

    rule drain_pmu if (accum.send_to_pmu.dataout() matches tagged Valid .msg);
        output_pmu.enq(msg);
        accum.send_to_pmu.ack();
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
        let state <- accum.set_new_config(cfg);
        configured <= True;
    endrule

    rule set_state_accum if (!set_state && configured);
        accum.set_default_config();
        set_state <= True;
    endrule

    for (Int#(32) i = 0; i < 16; i = i + 1) begin 
        rule send (state == i);
            let tile = Tag_Tile(1);
            input_ext.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tile, state_to_st(i), 0, 0), id: GlobalPortID{ sid: StreamID{ id: 0, compute_type: ComputeType_MU }, pid: 0 }});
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
            $display("Expected tile 4, got %d", tpl_1(k.body.Tag_Inner).Tag_Tile);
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