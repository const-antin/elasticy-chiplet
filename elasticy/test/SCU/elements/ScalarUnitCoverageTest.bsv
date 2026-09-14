import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import StmtFSM::*;
import ReconfigurableScalarUnit::*;
import TestBase::*;

// Asymmetric tiles verify row/column orientation, every selected scalar,
// stop-driven selection, and stable transactions under output backpressure.
module mkScalarUnitExtractionCoverageTest(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(3)) phase <- mkReg(0);
    Reg#(UInt#(16)) sent <- mkReg(0);
    Reg#(UInt#(16)) received <- mkReg(0);
    Reg#(UInt#(16)) column <- mkReg(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) last_cycle <- mkReg(0);
    Integer count = 12 * valueOf(TILE_SIZE);
    function StopToken stop(UInt#(16) n);
        // More than TILE_SIZE row boundaries before a reset, repeated st=0,
        // and an explicit high-rank reset from a nonzero column.
        return n % fromInteger(3 * valueOf(TILE_SIZE)) == fromInteger(3 * valueOf(TILE_SIZE) - 1) ? 3 : (n % 3 == 0 ? 0 : 1);
    endfunction
    function ChannelMessage message(Tile tile, StopToken st, UInt#(16) n);
        GlobalPortID id = gid; id.pid = truncate(n);
        return ChannelMessage {id:id, body:tagged Tag_Data tuple3(tagged Tag_Tile tile, st, truncate(n))};
    endfunction
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 2000) begin $display("FAIL extraction timeout"); test_failure(); end
    endrule
    rule configure (!configured);
        cu.set_new_config(tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyConfig {
            filter_mask: False, split_row: unpack(pack(phase)[0]), input_idx:1, output_idx:3});
        configured <= True; sent <= 0; received <= 0; column <= 0;
    endrule
    rule producer (configured && sent <= fromInteger(count));
        Tile payload = 0;
        for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1)
            for (Integer c = 0; c < valueOf(TILE_SIZE); c = c + 1) begin
                Bit#(SizeOf#(Scalar)) value = truncate(pack(sent + fromInteger(r * 3 + c + 1)));
                payload = payload | (zeroExtend(value) << ((r * valueOf(TILE_SIZE) + c) * valueOf(SizeOf#(Scalar))));
            end
        inputs[1].enq(pack(sent == fromInteger(count) ? ChannelMessage {id:gid,body:tagged Tag_EndToken} : message(payload,stop(sent),sent)));
        sent <= sent + 1;
    endrule
    rule consumer (configured && received <= fromInteger(count) && (phase < 2 || cycle % 9 >= 5));
        Tile expected_tile = 0;
        for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
            UInt#(16) value = received + 1 + (phase % 2 == 1 ? column * 3 + fromInteger(i) : fromInteger(i * 3) + column);
            Bit#(SizeOf#(Scalar)) scalar = truncate(pack(value));
            expected_tile = expected_tile | (zeroExtend(scalar) << (i * valueOf(SizeOf#(Scalar))));
        end
        ChannelMessage expected = received == fromInteger(count) ? ChannelMessage {id:gid,body:tagged Tag_EndToken} :
            message(expected_tile, stop(received) == 1 ? 2 : stop(received), received);
        if (outputs[3].first != pack(expected)) begin $display("FAIL extraction phase=%0d n=%0d col=%0d expected=%h got=%h",phase,received,column,pack(expected),outputs[3].first); test_failure(); end
        if (phase < 2 && received > 0 && cycle != last_cycle + 1) begin $display("FAIL extraction II1"); test_failure(); end
        if (stop(received) >= 2) column <= 0;
        else if (stop(received) == 1) column <= (column + 1) % fromInteger(valueOf(TILE_SIZE));
        outputs[3].deq; received <= received + 1; last_cycle <= cycle;
    endrule
    rule monitorEnd (configured && received == fromInteger(count+1));
        if (!cu.all_outputs_end_token_dequeued) begin $display("FAIL extraction End ack"); test_failure(); end
    endrule
    rule complete (configured && received == fromInteger(count+1));
        if (phase == 3) begin $display("PASS CU extraction columns/wrap/reset/metadata/both_axes/II1/stalls/End"); test_success(); end
        phase <= phase + 1; configured <= False;
    endrule
endmodule

module mkScalarUnitRetileBoundaryTest(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(UInt#(16)) row <- mkReg(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 300) begin $display("FAIL retile boundary timeout"); test_failure(); end
    endrule
    function ChannelMessageBits msg(Tile tile, StopToken st);
        return pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(tagged Tag_Tile tile,st,1)});
    endfunction
    Tile full = 0;
    for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1)
        full = full | (fromInteger(r+1) << (r * valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar))));
    mkAutoFSM(seq
        cu.set_new_config(tagged Valid tagged Tag_AccumRetile AccumRetileConfig {rank:2,input_idx:1,output_idx:3});
        for (row <= 0; row < fromInteger(valueOf(TILE_SIZE)); row <= row + 1)
            inputs[1].enq(msg(zeroExtend(pack(row+1)),0));
        delay(7);
        action
            if (outputs[3].first != msg(full,0)) begin $display("FAIL capacity-only retile rank expected=0 got=%h",outputs[3].first); test_failure(); end
            outputs[3].deq;
        endaction
        inputs[1].enq(msg(71,0));
        inputs[1].enq(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
        delay(7);
        action
            if (outputs[3].first != pack(ChannelMessage {id:gid,body:tagged Tag_EndToken})) begin $display("FAIL unfinished retile End"); test_failure(); end
            outputs[3].deq;
        endaction
        await(cu.all_outputs_end_token_dequeued);
        cu.set_new_config(tagged Valid tagged Tag_AccumRetile AccumRetileConfig {rank:2,input_idx:1,output_idx:3});
        inputs[1].enq(msg(9,2));
        action
            if (outputs[3].first != msg(9,0)) begin $display("FAIL unfinished retile leaked packing"); test_failure(); end
            outputs[3].deq;
            $display("PASS CU capacity-only closure and unfinished End discard/reset"); test_success();
        endaction
    endseq);
endmodule

// Expected-rejection tests: the runner requires the named ERROR diagnostic.
module mkCUInvalidConfig#(UInt#(2) which)(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    function ChannelMessageBits msg(Tile tile, StopToken st);
        return pack(ChannelMessage {id:gid,body:tagged Tag_Data tuple3(tagged Tag_Tile tile,st,0)});
    endfunction
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 50) begin $display("FAIL missing CU invalid-input rejection which=%0d",which); test_failure(); end
    endrule
    rule drain;
        outputs[3].deq;
    endrule
    mkAutoFSM(seq
        action
            if (which == 0)
                cu.set_new_config(tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyConfig {filter_mask:True,split_row:False,input_idx:0,output_idx:3});
            else if (which == 1)
                cu.set_new_config(tagged Valid tagged Tag_RowWiseAppend RowWiseAppendConfig {row_rank:1,tensor_idx:0,vector_idx:1,index_idx:2,output_idx:3});
            else
                cu.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {num_cols:fromInteger(valueOf(TILE_SIZE)),tensor_idx:0,vector_idx:1,index_idx:2,output_idx:3});
        endaction
        inputs[2].enq(msg(fromInteger(valueOf(TILE_SIZE)),2));
        inputs[1].enq(msg(9,2));
        // The index is exactly one past a single physical tile. Crossing this
        // boundary must reject, not apply the index to the following matrix.
        inputs[0].enq(msg(0,2));
        delay(100);
    endseq);
endmodule
module mkScalarUnitExtractionMaskRejectTest(Test);
    let test <- mkCUInvalidConfig(0); return test;
endmodule
module mkScalarUnitRowAppendBoundsRejectTest(Test);
    let test <- mkCUInvalidConfig(1); return test;
endmodule
module mkScalarUnitColAppendBoundsRejectTest(Test);
    let test <- mkCUInvalidConfig(2); return test;
endmodule
