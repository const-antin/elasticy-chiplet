import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import ReconfigurableScalarUnit::*;
import TestBase::*;

// Actual CU: 3x4 and 4x3 tile grids at II=1; then ragged row lengths
// 2,4,3,3 under output stalls. Every scalar in replacement vectors is checked.
module mkAppendGridCoverage#(Bool columns)(Test);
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
        return n % 12 == 11 ? 2 : (phase == 2 ? (n % 12 == 1 || n % 12 == 5 || n % 12 == 8 ? 1 : 0) : (n % (phase == 0 ? 4 : 3) == (phase == 0 ? 3 : 2) ? 1 : 0));
    endfunction
    rule configure (!configured);
        if (columns)
            cu.set_new_config(tagged Valid tagged Tag_ColWiseAppend ColWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 3, num_cols: fromInteger(4 * valueOf(TILE_SIZE) - 1)});
        else
            cu.set_new_config(tagged Valid tagged Tag_RowWiseAppend RowWiseAppendConfig {
                tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 3, row_rank: 1});
        configured <= True;
        tensor_sent <= 0; vector_sent <= 0; index_sent <= 0; received <= 0;
    endrule
    rule tensorProducer (configured && received < 49 && tensor_sent <= 48);
        inputs[0].enq(pack(tensor_sent == 48 ? endMessage :
            dataMessage('1, tensorST(tensor_sent), truncate(tensor_sent), tensor_sent)));
        tensor_sent <= tensor_sent + 1;
    endrule
    rule vectorProducer (configured && received < 49 && vector_sent <= (columns ? (phase == 0 ? 12 : 16) : (phase == 1 ? 12 : 16)));
        let limit = columns ? (phase == 0 ? 12 : 16) : (phase == 1 ? 12 : 16);
        Tile value = 0;
        for (Integer c = 0; c < valueOf(TILE_SIZE); c = c + 1) begin
            Bit#(SizeOf#(Scalar)) scalar = truncate(pack(vector_sent + fromInteger(c+1)));
            value = value | (zeroExtend(scalar) << (c * valueOf(SizeOf#(Scalar))));
        end
        inputs[1].enq(pack(vector_sent == limit ? endMessage : dataMessage(value, 1, 0, vector_sent)));
        vector_sent <= vector_sent + 1;
    endrule
    rule indexProducer (configured && received < 49 && index_sent <= 4);
        let limit = 4;
        Tile index = fromInteger(2 * valueOf(TILE_SIZE) - 1);
        inputs[2].enq(pack(index_sent == limit ? endMessage : dataMessage(index, 2, 0, index_sent)));
        index_sent <= index_sent + 1;
    endrule
    rule consumer (configured && received <= 48 && (phase != 2 || cycle % 8 >= 3));
        ChannelMessage actual = unpack(outputs[3].first);
        UInt#(8) cols = phase == 0 ? 4 : 3;
        UInt#(8) rows = phase == 0 ? 3 : 4;
        UInt#(8) local_n = received % 12;
        Bool patch = phase == 2 ? (columns ? (local_n == 1 || local_n == 3 || local_n == 7 || local_n == 10) : local_n >= 2 && local_n <= 5) :
            (columns ? received % cols == 1 : local_n / cols == 1);
        UInt#(8) vector_index = phase == 2 ? ((received / 12) * 4 +
            (columns ? (local_n < 2 ? 0 : (local_n < 6 ? 1 : (local_n < 9 ? 2 : 3))) : local_n - 2)) :
            (columns ? received / cols : (received / 12) * cols + received % cols);
        // Fill every scalar in vector row zero; verify all row/column cells,
        // not just the first scalar in the replacement lane.
        Tile expected_tile = '1;
        for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1)
            for (Integer c = 0; c < valueOf(TILE_SIZE); c = c + 1)
                if (patch && (columns ? c == valueOf(TILE_SIZE)-1 : r == valueOf(TILE_SIZE)-1)) begin
                    Integer pos = (r * valueOf(TILE_SIZE) + c) * valueOf(SizeOf#(Scalar));
                    Bit#(SizeOf#(Scalar)) value = truncate(pack(vector_index + fromInteger(columns ? r+1 : c+1)));
                    expected_tile[pos + valueOf(SizeOf#(Scalar))-1:pos] = value;
                end
        ChannelMessage expected = received == 48 ? endMessage :
            dataMessage(expected_tile, tensorST(received), truncate(received), received);
        if (actual != expected) begin
            $display("FAIL append data columns=%b phase=%0d token=%0d", columns, phase, received); test_failure();
        end
        if (phase != 2 && received > 0 && received < 48 && cycle != last_cycle + 1) begin
            $display("FAIL append II1 columns=%b phase=%0d token=%0d last=%0d cycle=%0d", columns, phase, received, last_cycle, cycle); test_failure();
        end
        if (received == 0) first_cycle <= cycle;
        if (received == 47) $display("Append columns=%b phase=%0d: 48 outputs in %0d cycles", columns, phase, cycle - first_cycle + 1);
        last_cycle <= cycle;
        outputs[3].deq;
        received <= received + 1;
    endrule
    rule finishPhase (configured && received == 49);
        if (!cu.all_outputs_end_token_dequeued || tensor_sent != 49 || vector_sent != (columns ? (phase == 0 ? 13 : 17) : (phase == 1 ? 13 : 17)) || index_sent != 5) begin
            $display("FAIL append completion/consumption"); test_failure();
        end
        if (phase == 2) begin $display("PASS actual CU append 3x4/4x3/ragged grids II1 and stalls columns=%b", columns); test_success(); end
        else begin phase <= phase + 1; configured <= False; end
    endrule
endmodule
module mkScalarUnitRowAppendGridCoverageTest(Test);
    let test <- mkAppendGridCoverage(False); return test;
endmodule
module mkScalarUnitColAppendGridCoverageTest(Test);
    let test <- mkAppendGridCoverage(True); return test;
endmodule
