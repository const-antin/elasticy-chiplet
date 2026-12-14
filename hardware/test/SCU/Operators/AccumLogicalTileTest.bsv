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

`include "src/SCU/Operators/AccumLogicalTile.bsv"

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

module mkAccumLogicalTileTest(Test);
    let accum_rank = 3;
    let alu <- mkALU();

    // The commit interfaces carry packed bits, so the harness FIFOs must too.
    FIFOF#(ChannelMessageBits) input_ext <- mkFIFOF();
    FIFOF#(ChannelMessageBits) input_pmu <- mkFIFOF();
    FIFOF#(ChannelMessageBits) output_ext <- mkFIFOF();
    FIFOF#(ChannelMessageBits) output_pmu <- mkFIFOF();

    let accum <- mkAccumLogicalTile(alu.compute_binary, accum_rank);
    FIFO#(ChannelMessageBits) sized_fifo <- mkSizedFIFO(128);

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
        Maybe#(ReconfigurableComputeUnitConfig) cfg = tagged Valid tagged Tag_AccumLogicalTile AccumulateLogicalTileConfig {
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
        set_state <= True;
    endrule

    for (Int#(32) i = 0; i < 16; i = i + 1) begin 
        rule send (state == i);
            let tile = Tag_Tile(1);
            input_ext.enq(pack(ChannelMessage {body: tagged Tag_Data tuple4(tile, state_to_st(i), 0, 0), id: GlobalPortID{ sid: StreamID{ id: 0, compute_type: ComputeType_MU }, pid: 0 }}));
            state <= state + 1;
        endrule
    end

    rule connect_accum_to_buf;
        let k <- toGet(output_pmu).get();
        sized_fifo.enq(k);
    endrule

    rule connect_partial_to_accum;
        let k <- toGet(sized_fifo).get();
        ChannelMessage km = unpack(k);
        $display("connect_partial_to_accum: ", fshow(km));
        input_pmu.enq(k);
    endrule

    rule drain;
        ChannelMessageBits kb <- toGet(output_ext).get();
        ChannelMessage k = unpack(kb);
        
        if (tpl_1(k.body.Tag_Data).Tag_Tile != 4 || tpl_2(k.body.Tag_Data) != state_to_output_st(drained)) begin
            $display("FAIL: %s", fshow(k));
            $display("Expected st: %d", state_to_output_st(drained));
            $display("Expected tile 4, got %d", tpl_1(k.body.Tag_Data).Tag_Tile);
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

// ============================================================================
// The same operator at tiny_linear_two's real geometry (GH #2).
//
// CU0 there reduces the matmul's K dimension: 4 chunks of one 32x32 block each,
// and a 32x32 block is 8x8 = 64 tiles at TILE_SIZE=4. Token ladder per chunk is
// st=1 at each row of 8, st=2 at the block close, and st=3 closes the reduction.
// 256 tiles in must therefore produce 64 out. If the operator instead forwards
// chunks unreduced, the count comes out 4x high -- which is the volume the
// program's output buffer actually absorbed before it ran out of storage.
// ============================================================================
typedef 8  TL2_TILES_PER_ROW;
typedef 8  TL2_ROWS;
typedef 4  TL2_GROUPS;

module mkAccumLogicalTileTinyLinearTwoTest(Test);
    let accum_rank = 3;
    let alu <- mkALU();

    FIFOF#(ChannelMessageBits) input_ext  <- mkFIFOF();
    FIFOF#(ChannelMessageBits) input_pmu  <- mkFIFOF();
    FIFOF#(ChannelMessageBits) output_ext <- mkFIFOF();
    FIFOF#(ChannelMessageBits) output_pmu <- mkFIFOF();

    let accum <- mkAccumLogicalTile(alu.compute_binary, accum_rank);
    // Stands in for the scratch PMU that holds the running partials.
    FIFO#(ChannelMessageBits) sized_fifo <- mkSizedFIFO(128);

    Integer group_tiles = valueOf(TL2_TILES_PER_ROW) * valueOf(TL2_ROWS);
    Integer total_in    = group_tiles * valueOf(TL2_GROUPS);

    Reg#(Int#(32)) sent    <- mkReg(0);
    Reg#(Int#(32)) drained <- mkReg(0);
    Reg#(Int#(32)) cycles  <- mkReg(0);
    Reg#(Bool) configured  <- mkReg(False);

    mkConnection(input_ext, accum.recv_from_ext);
    mkConnection(input_pmu, accum.recv_from_pmu);

    rule count_cycles;
        cycles <= cycles + 1;
    endrule

    rule drain_ext if (accum.send_to_ext.dataout() matches tagged Valid .msg);
        output_ext.enq(msg);
        accum.send_to_ext.ack();
    endrule

    rule drain_pmu if (accum.send_to_pmu.dataout() matches tagged Valid .msg);
        output_pmu.enq(msg);
        accum.send_to_pmu.ack();
    endrule

    rule configure if (!configured);
        Maybe#(ReconfigurableComputeUnitConfig) cfg = tagged Valid tagged Tag_AccumLogicalTile AccumulateLogicalTileConfig {
            rank: accum_rank,
            opc: ADD_BF16,
            input_idx: 0,
            partial_input_idx: 1,
            partial_output_idx: 1,
            output_idx: 0
        };
        let s <- accum.set_new_config(cfg);
        configured <= True;
    endrule

    rule send (configured && sent < fromInteger(total_in));
        Int#(32) pos_in_group = sent % fromInteger(group_tiles);
        Bool row_end   = (pos_in_group % fromInteger(valueOf(TL2_TILES_PER_ROW)))
                         == fromInteger(valueOf(TL2_TILES_PER_ROW) - 1);
        Bool group_end = pos_in_group == fromInteger(group_tiles - 1);
        Bool last      = sent == fromInteger(total_in - 1);
        StopToken st = last ? 3 : (group_end ? 2 : (row_end ? 1 : 0));
        input_ext.enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple4(Tag_Tile(1), st, 0, 0),
            id: GlobalPortID{ sid: StreamID{ id: 0, compute_type: ComputeType_MU }, pid: 0 }}));
        sent <= sent + 1;
    endrule

    rule connect_accum_to_buf;
        let k <- toGet(output_pmu).get();
        sized_fifo.enq(k);
    endrule

    rule connect_partial_to_accum;
        let k <- toGet(sized_fifo).get();
        input_pmu.enq(k);
    endrule

    // Reduction removes the outer (chunk) dimension, so the surviving ladder is
    // the within-chunk one, closed one level lower on the final tile.
    function StopToken expected_st(Int#(32) j);
        Bool row_end = (j % fromInteger(valueOf(TL2_TILES_PER_ROW)))
                       == fromInteger(valueOf(TL2_TILES_PER_ROW) - 1);
        return (j == fromInteger(group_tiles - 1)) ? 2 : (row_end ? 1 : 0);
    endfunction

    rule drain;
        ChannelMessageBits kb <- toGet(output_ext).get();
        ChannelMessage k = unpack(kb);
        Tile got_tile = tpl_1(k.body.Tag_Data).Tag_Tile;
        StopToken got_st = tpl_2(k.body.Tag_Data);
        if (drained >= fromInteger(group_tiles)) begin
            $display("FAIL: operator emitted more than %0d tiles (got %0d) -- chunks are not being reduced",
                     group_tiles, drained + 1);
            test_failure_with_code(1);
        end else if (got_tile != fromInteger(valueOf(TL2_GROUPS)) || got_st != expected_st(drained)) begin
            $display("FAIL at output %0d: tile=%0d (expected %0d) st=%0d (expected %0d)",
                     drained, got_tile, valueOf(TL2_GROUPS), got_st, expected_st(drained));
            test_failure_with_code(1);
        end
        drained <= drained + 1;
    endrule

    rule finish (drained == fromInteger(group_tiles));
        $display("SUCCESS: %0d tiles in -> %0d out (%0d:1 reduction), values and stop tokens correct",
                 total_in, drained, valueOf(TL2_GROUPS));
        test_success();
    endrule

    rule timeout (cycles > 200000);
        $display("FAIL: TIMEOUT after %0d cycles -- sent %0d/%0d, drained %0d/%0d",
                 cycles, sent, total_in, drained, group_tiles);
        test_failure_with_code(1);
    endrule
endmodule
