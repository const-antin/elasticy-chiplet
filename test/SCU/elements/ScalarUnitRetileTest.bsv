import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Configs::*;
import ReconfigurableScalarUnit::*;
import TestBase::*;

module mkScalarUnitRetileTest(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) row <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 500) begin $display("CU retile timeout"); test_failure(); end
    endrule
    function ChannelMessageBits dataMsg(Tile tile, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 1), id: gid});
    endfunction
    function Action check(Tile tile, StopToken st);
        return action
            let expected = dataMsg(tile, st);
            if (outputs[3].first != expected) begin
                $display("CU payload mismatch expected %h got %h", expected, outputs[3].first);
                test_failure();
            end
            outputs[3].deq;
        endaction;
    endfunction
    Tile full = 0;
    for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1)
        full = full | (fromInteger(r + 1) << (r * valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar))));
    mkAutoFSM(seq
        action
            let cfg = tagged Tag_AccumRetile AccumRetileConfig {rank: 2, input_idx: 1, output_idx: 3};
            cu.set_new_config(tagged Valid cfg);
            let {ins, outs} = decodeComputeUnitIndices(cfg);
            if (ins[0] != tagged Valid 1 || outs[0] != tagged Valid 3 || get_selected_cu(tagged Valid cfg) != Accum_Selected) test_failure();
        endaction
        // A full physical group closes with a valid semantic rank boundary.
        for (row <= 0; row < fromInteger(valueOf(TILE_SIZE)); row <= row + 1)
            inputs[1].enq(dataMsg(zeroExtend(pack(row + 1)), row + 1 == fromInteger(valueOf(TILE_SIZE)) ? 2 : 0));
        check(full, 0);
        // Rank-triggered partial group retains the drain token metadata.
        inputs[1].enq(dataMsg(7, 3));
        check(7, 1);
        // Fill output FIFO, then hold a third group and End upstream.
        inputs[1].enq(dataMsg(8, 2));
        inputs[1].enq(dataMsg(9, 2));
        inputs[1].enq(dataMsg(10, 2));
        inputs[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        delay(8);
        action if (cu.all_outputs_end_token_dequeued()) test_failure(); endaction
        check(8, 0);
        check(9, 0);
        check(10, 0);
        action
            ChannelMessage m = unpack(outputs[3].first);
            if (m.body != tagged Tag_EndToken) test_failure();
            outputs[3].deq;
        endaction
        await(cu.all_outputs_end_token_dequeued());
        // Switch the SAME accumulator register back to arithmetic mode.
        cu.set_new_config(tagged Valid tagged Tag_Accum AccumulateConfig {rank: 0, opc: ADD_BF16, init: 0, input_idx: 1, output_idx: 3});
        inputs[1].enq(dataMsg(23, 0));
        check(23, 0);
        // Arithmetic End must flush only when the full output FIFO accepts it.
        cu.set_new_config(tagged Valid tagged Tag_Accum AccumulateConfig {rank: 2, opc: ADD_BF16, init: 0, input_idx: 1, output_idx: 3});
        inputs[1].enq(dataMsg(4, 2));
        inputs[1].enq(dataMsg(5, 2));
        inputs[1].enq(dataMsg(6, 0));
        inputs[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        delay(8);
        action if (cu.all_outputs_end_token_dequeued()) test_failure(); endaction
        check(4, 0);
        check(5, 0);
        action
            ChannelMessage expected = ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 6, 2, 0), id: gid};
            if (outputs[3].first != pack(expected)) test_failure();
            outputs[3].deq;
        endaction
        action
            ChannelMessage m = unpack(outputs[3].first);
            if (m.body != tagged Tag_EndToken) test_failure();
            outputs[3].deq;
        endaction
        await(cu.all_outputs_end_token_dequeued());
        // Extraction is selected and routed by CU as well.
        cu.set_new_config(tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyConfig {filter_mask: False, split_row: False, input_idx: 1, output_idx: 3});
        inputs[1].enq(dataMsg(7, 2));
        check(7, 2);
        cu.set_new_config(tagged Valid tagged Tag_RowWiseAppend RowWiseAppendConfig {row_rank: 1, tensor_idx: 1, vector_idx: 0, index_idx: 2, output_idx: 3});
        inputs[2].enq(dataMsg(1, 2));
        inputs[0].enq(dataMsg(7, 2));
        inputs[1].enq(dataMsg(0, 2));
        delay(5);
        check(7 << (valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar))), 2);
        action
            inputs[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
            inputs[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
            inputs[2].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        endaction
        action
            ChannelMessage m = unpack(outputs[3].first);
            if (m.body != tagged Tag_EndToken) test_failure();
            outputs[3].deq;
        endaction
        await(cu.all_outputs_end_token_dequeued());
        cu.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {num_cols: fromInteger(valueOf(TILE_SIZE)), tensor_idx: 1, vector_idx: 0, index_idx: 2, output_idx: 3});
        inputs[2].enq(dataMsg(1, 2));
        inputs[0].enq(dataMsg(7, 2));
        inputs[1].enq(dataMsg(0, 2));
        delay(5);
        check(7 << (valueOf(SizeOf#(Scalar))), 2);
        action
            inputs[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
            inputs[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
            inputs[2].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        endaction
        action
            ChannelMessage m = unpack(outputs[3].first);
            if (m.body != tagged Tag_EndToken) test_failure();
            outputs[3].deq;
        endaction
        await(cu.all_outputs_end_token_dequeued());
        cu.set_new_config(tagged Invalid);
        action
            if (!cu.all_outputs_end_token_dequeued()) test_failure();
            $display("CU retile migration PASS"); test_success();
        endaction
    endseq);
endmodule

// Once full, the CU pipeline accepts and emits one packing group each cycle.
module mkScalarUnitRetileThroughputTest(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) last_cycle <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles > 100) test_failure();
    endrule
    rule configure (!configured);
        cu.set_new_config(tagged Valid tagged Tag_AccumRetile AccumRetileConfig {rank: 2, input_idx: 1, output_idx: 3});
        configured <= True;
    endrule
    rule drive (configured && sent < 32);
        inputs[1].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), 2, 1), id: gid}));
        sent <= sent + 1;
    endrule
    rule consume (configured);
        ChannelMessage expected = ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(received)), 0, 1), id: gid};
        if (outputs[3].first != pack(expected) || (received > 0 && cycles != last_cycle + 1)) test_failure();
        outputs[3].deq;
        received <= received + 1;
        last_cycle <= cycles;
        if (received == 31) begin $display("CU retile throughput=1 PASS"); test_success(); end
    endrule
endmodule
