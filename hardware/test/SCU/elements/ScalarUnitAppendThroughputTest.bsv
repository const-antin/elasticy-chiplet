import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import ReconfigurableScalarUnit::*;
import TestBase::*;

// Real CU FIFO dispatch: singleton matrices/new index each cycle, then 2x2
// tile grids (seek/patch/row restart), then the same grids with output stalls.
module mkAppendThroughput#(Bool columns)(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_CU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let cu <- mkReconfigurableComputeUnit(inputs, outputs, my_id, 0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(8)) tensor_sent <- mkReg(0);
    Reg#(UInt#(8)) vector_sent <- mkReg(0);
    Reg#(UInt#(8)) index_sent <- mkReg(0);
    Reg#(UInt#(8)) received <- mkReg(0);
    Reg#(UInt#(12)) cycle <- mkReg(0);
    Reg#(UInt#(12)) first_cycle <- mkReg(0);
    Reg#(UInt#(12)) last_cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 1000) begin $display("FAIL append throughput timeout"); test_failure(); end
    endrule
    function ChannelMessage dataMessage(Tile payload, StopToken st, TileSt tst, UInt#(8) n);
        GlobalPortID id = gid;
        id.pid = truncate(n);
        return ChannelMessage {id: id, body: tagged Tag_Data tuple3(tagged Tag_Tile payload, st, tst)};
    endfunction
    function ChannelMessage endMessage();
        return ChannelMessage {id: gid, body: tagged Tag_EndToken};
    endfunction
    function StopToken tensorST(UInt#(8) n);
        return phase == 0 || n % 4 == 3 ? 2 : (n % 2 == 1 ? 1 : 0);
    endfunction
    rule configure (!configured);
        if (columns)
            cu.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 3, num_cols: fromInteger(2 * valueOf(TILE_SIZE))});
        else
            cu.set_new_config(tagged Valid tagged Tag_RowWiseAppend RowWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 3, row_rank: 1});
        configured <= True;
        tensor_sent <= 0; vector_sent <= 0; index_sent <= 0; received <= 0;
    endrule
    rule tensorProducer (configured && received < 65 && tensor_sent <= 64);
        inputs[0].enq(pack(tensor_sent == 64 ? endMessage :
            dataMessage(0, tensorST(tensor_sent), truncate(tensor_sent), tensor_sent)));
        tensor_sent <= tensor_sent + 1;
    endrule
    rule vectorProducer (configured && received < 65 && vector_sent <= (phase == 0 ? 64 : 32));
        let limit = phase == 0 ? 64 : 32;
        Tile value = zeroExtend(pack(1 + vector_sent % 7));
        inputs[1].enq(pack(vector_sent == limit ? endMessage : dataMessage(value, 1, 0, vector_sent)));
        vector_sent <= vector_sent + 1;
    endrule
    rule indexProducer (configured && received < 65 && index_sent <= (phase == 0 ? 64 : 16));
        let limit = phase == 0 ? 64 : 16;
        Tile index = phase == 0 ? zeroExtend(pack(index_sent % fromInteger(valueOf(TILE_SIZE)))) : fromInteger(valueOf(TILE_SIZE) + 1);
        inputs[2].enq(pack(index_sent == limit ? endMessage : dataMessage(index, 2, 0, index_sent)));
        index_sent <= index_sent + 1;
    endrule
    rule consumer (configured && received <= 64 && (phase != 2 || cycle % 8 >= 3));
        ChannelMessage actual = unpack(outputs[3].first);
        Bool patch = phase == 0 || (columns ? received % 2 == 1 : received % 4 >= 2);
        UInt#(8) vector_index = phase == 0 ? received :
            (columns ? received / 2 : (received / 4) * 2 + received % 2);
        Tile value = zeroExtend(pack(1 + vector_index % 7));
        UInt#(32) index = phase == 0 ? zeroExtend(received % fromInteger(valueOf(TILE_SIZE))) : 1;
        UInt#(32) shift_bits = index * fromInteger(valueOf(SizeOf#(Scalar)) * (columns ? 1 : valueOf(TILE_SIZE)));
        Tile expected_tile = patch ? value << shift_bits : 0;
        ChannelMessage expected = received == 64 ? endMessage :
            dataMessage(expected_tile, tensorST(received), truncate(received), received);
        if (actual != expected) begin
            $display("FAIL append data columns=%b phase=%0d token=%0d", columns, phase, received); test_failure();
        end
        if (phase != 2 && received > 0 && received < 64 && cycle != last_cycle + 1) begin
            $display("FAIL append II1 columns=%b phase=%0d token=%0d last=%0d cycle=%0d", columns, phase, received, last_cycle, cycle); test_failure();
        end
        if (received == 0) first_cycle <= cycle;
        if (received == 63) $display("Append columns=%b phase=%0d: 64 outputs in %0d cycles", columns, phase, cycle - first_cycle + 1);
        last_cycle <= cycle;
        outputs[3].deq;
        received <= received + 1;
    endrule
    rule finishPhase (configured && received == 65);
        if (!cu.all_outputs_end_token_dequeued || tensor_sent != 65 || vector_sent != (phase == 0 ? 65 : 33) || index_sent != (phase == 0 ? 65 : 17)) begin
            $display("FAIL append completion/consumption"); test_failure();
        end
        if (phase == 2) begin $display("PASS actual CU append II1 and stalls columns=%b", columns); test_success(); end
        else begin phase <= phase + 1; configured <= False; end
    endrule
endmodule
module mkScalarUnitRowAppendThroughputTest(Test);
    let test <- mkAppendThroughput(False);
    return test;
endmodule
module mkScalarUnitColAppendThroughputTest(Test);
    let test <- mkAppendThroughput(True);
    return test;
endmodule
