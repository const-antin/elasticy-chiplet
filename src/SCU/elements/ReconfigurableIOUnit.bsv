import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Transpose_tile::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEIOUNIT
`define DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(args) if (False) $display args
`endif

typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

typedef 8 MAX_RANK;

// Off-chip FIFO types for IO synthesis
typedef struct {
    UInt#(32) addr;
    Tile      data;
} IOOCWriteReq deriving (Bits, Eq, FShow);

typedef Bit#(SizeOf#(IOOCWriteReq)) IOOCWriteReqBits;
typedef Bit#(32)                     IOOCReadReqBits;
typedef Bit#(SizeOf#(Tile))          IOOCReadRspBits;

typedef enum {
    IO_NONE,
    IO_AR_LINEAR,
    IO_AR_DYNAMIC,
    IO_AR_RANDOM,
    IO_AW_LINEAR,
    IO_AW_RANDOM,
    IO_SELECT_GEN,
    IO_META_DATA_GEN
} ActiveIOOp deriving (Bits, Eq, FShow);

interface ReconfigurableIOUnit_IFC;
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
    method Bool all_outputs_end_token_dequeued();

    interface Get#(IOOCReadReqBits)  oc_rd_req;
    interface Put#(IOOCReadRspBits)  oc_rd_rsp;
    interface Get#(IOOCWriteReqBits) oc_wr;
endinterface

module mkReconfigurableIOUnit#(
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableIOUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    // ===================================================================
    // Input/Output selectors (physical <-> logical port mapping)
    // ===================================================================
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector  <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // ===================================================================
    // Off-chip FIFOs (shared across all modes)
    // ===================================================================
    FIFOF#(IOOCReadReqBits)  oc_rd_req_fifo  <- mkFIFOF;
    FIFOF#(IOOCReadRspBits)  oc_rd_rsp_fifo  <- mkFIFOF;
    FIFOF#(IOOCWriteReqBits) oc_wr_fifo      <- mkSizedFIFOF(4);

    // ===================================================================
    // Operator identity + configuration state
    // ===================================================================
    Reg#(ActiveIOOp)      active_op  <- mkConfigReg(IO_NONE);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    Reg#(GlobalPortID) rg_id <- mkRegU;

    // ===================================================================
    // Demuxed inputs / unit output wires
    // ===================================================================
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) demuxed_in  <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) unit_output <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, PulseWire) output_acked <- replicateM(mkPulseWire);
    Vector#(NUM_PORTS, PulseWire) unit_accept  <- replicateM(mkPulseWireOR);

    // ===================================================================
    // Shared state registers (used across modes)
    // ===================================================================
    Reg#(Vector#(8, UInt#(32))) tensor_shape <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) out_shape    <- mkReg(replicate(0));
    Reg#(Vector#(8, UInt#(32))) stride       <- mkReg(replicate(0));
    Reg#(Bool) transposed                    <- mkReg(False);
    Reg#(Int#(32)) file_path_id              <- mkReg(0);

    // Multi-dim walker state
    Reg#(Vector#(8, UInt#(32))) extent    <- mkReg(replicate(1));
    Reg#(Vector#(8, Bool))      activeReg <- mkReg(replicate(False));
    Reg#(Vector#(8, UInt#(32))) idxV      <- mkReg(replicate(0));
    Reg#(UInt#(4))              lastDim   <- mkReg(0);

    Reg#(Bool)     opened     <- mkReg(False);
    Reg#(Bool)     metaReady  <- mkReg(False);
    Reg#(Bool)     doneReading <- mkReg(False);

    // AR_Linear: ragged support
    Reg#(Vector#(8, Bool)) ragged <- mkReg(replicate(False));
    Reg#(Vector#(64, UInt#(32))) raggedExtents <- mkReg(replicate(0));

    // AR_Dynamic state
    Reg#(StopToken) rg_trigger_rank <- mkReg(0);
    Reg#(UInt#(32)) totalTiles      <- mkReg(0);
    Reg#(UInt#(32)) emitted         <- mkReg(0);

    // AR_Random state
    Reg#(Int#(32)) base_addr    <- mkReg(0);
    Reg#(Int#(32)) scale_row    <- mkReg(0);
    Reg#(Int#(32)) scale_col    <- mkReg(0);
    Reg#(Bool)      haveReq <- mkConfigReg(False);
    Reg#(Scalar)    logicalAddr <- mkReg(0);
    Reg#(UInt#(32)) blockBase   <- mkReg(0);
    Reg#(UInt#(32)) sr_u        <- mkReg(0);
    Reg#(UInt#(32)) sc_u        <- mkReg(0);
    Reg#(UInt#(32)) blkTiles    <- mkReg(0);
    Reg#(UInt#(32)) r_idx[3]    <- mkCReg(3, 0);
    Reg#(UInt#(32)) c_idx[3]    <- mkCReg(3, 0);

    // AW state
    Reg#(Bool)      doneWriting <- mkReg(False);
    Reg#(UInt#(32)) totalNeeded <- mkReg(0);
    Reg#(UInt#(32)) seen        <- mkReg(0);
    // AW_Random
    Reg#(Bool)      aw_haveAddr <- mkReg(False);
    Reg#(UInt#(32)) aw_curAddr  <- mkReg(0);
    Reg#(UInt#(32)) aw_blkCount <- mkReg(0);

    // SelectGen / MetaDataGen
    Reg#(Int#(32)) nextIdx <- mkReg(0);

    // Read pipeline: tracks whether we've issued a read and are waiting for response
    Reg#(Bool) rd_req_pending <- mkReg(False);

    // Tile counter (used by AR_Linear for address generation)
    Reg#(UInt#(32)) tile_counter <- mkReg(0);

    // Wire for staging next index (AR_Linear, AR_Dynamic)
    Wire#(Maybe#(Vector#(8, UInt#(32)))) nextIdxStaged <- mkDWire(tagged Invalid);
    Wire#(Maybe#(Bool)) doneStaged <- mkDWire(tagged Invalid);

    // ===================================================================
    // Helper functions
    // ===================================================================
    function UInt#(32) addrOf(UInt#(32) base_a, Vector#(8, UInt#(32)) strideV, Vector#(8, UInt#(32)) iV);
        UInt#(32) a = base_a;
        for (Integer d = 0; d < 8; d = d + 1) a = a + iV[d] * strideV[d];
        return a;
    endfunction

    function StopToken stopOf(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV, Vector#(64, UInt#(32)) ragExtV);
        StopToken st = 0;
        Bool carry = True;
        UInt#(4) activeDimsSeen = 0;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d]) begin
                activeDimsSeen = activeDimsSeen + 1;
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, ragExtV[iV[d-1]]);
                end
                Bool end_d = (iV[d] + 1 == effExt);
                if (carry && end_d) st = unpack(zeroExtend(pack(activeDimsSeen)));
                carry = carry && end_d;
            end
        end
        return st;
    endfunction

    function Vector#(8, UInt#(32)) bump(Vector#(8, UInt#(32)) iV, Vector#(8, UInt#(32)) extV, Vector#(8, Bool) actV, Vector#(8, Bool) raggedV, Vector#(64, UInt#(32)) ragExtV);
        Vector#(8, UInt#(32)) o = iV;
        Bool carry = True;
        for (Integer d = 7; d >= 0; d = d - 1) begin
            if (actV[d] && carry) begin
                UInt#(32) effExt = extV[d];
                if (d > 0) begin
                    if (raggedV[d-1]) effExt = min(effExt, ragExtV[o[d-1]]);
                end
                if (o[d] + 1 < effExt) begin
                    o[d]  = o[d] + 1;
                    carry = False;
                end else begin
                    o[d]  = 0;
                end
            end
        end
        return o;
    endfunction

    function UInt#(32) prodActive(Vector#(8, UInt#(32)) ts);
        UInt#(32) p = 1;
        for (Integer d = 0; d < 8; d = d + 1)
            if (ts[d] != 0) p = p * ts[d];
        return p;
    endfunction

    function UInt#(32) toU32(Int#(32) x_val);
        return unpack(pack(x_val));
    endfunction

    function StopToken stopFor_random(UInt#(32) r_i, UInt#(32) c_i, UInt#(32) sr_i, UInt#(32) sc_i);
        StopToken st = 0;
        Bool endC = (c_i + 1 == sc_i);
        Bool endR = (r_i + 1 == sr_i);
        if (endC) st = 1;
        if (endC && endR) st = 2;
        return st;
    endfunction

    function UInt#(32) physLine(UInt#(32) base_u, Scalar logA, UInt#(32) sr, UInt#(32) sc, UInt#(32) r_i, UInt#(32) c_i, Bool tpose);
        UInt#(32) rr = tpose ? c_i : r_i;
        UInt#(32) cc = tpose ? r_i : c_i;
        UInt#(32) perBlk = sr * sc;
        return base_u + (unpack(zeroExtend(pack(logA))) * perBlk) + (rr * sc) + cc;
    endfunction

    InnerPosition my_stage = unpack(zeroExtend(id));

    function Bool notForUnit(Integer idx);
        Bool rv = True;
        if (inputs[idx].notEmpty) begin
            ChannelMessage cm_idx = unpack(inputs[idx].first);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (
                    input_selector[i] matches tagged Valid .v &&&
                    v == fromInteger(idx)
                    &&& cm_idx.body matches tagged Tag_Inner .inner_tuple
                    &&& isValid(my_id)
                    &&& cm_idx.id.sid == my_id.Valid.sid
                    &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
                    )
                    begin
                    rv = False;
                end
            end
        end
        return rv;
    endfunction

    // ===================================================================
    // RULE: attach_inputs
    // ===================================================================
    rule attach_inputs if (!reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_in[i] <= tagged Valid unpack(inputs[v].first);
                end
            end
        end
    endrule

    // ===================================================================
    // RULE: init — open on first config
    // ===================================================================
    rule init if (!opened && configured == CONFIGURED && !reconfiguring && active_op != IO_NONE);
        opened <= True;
        doneReading <= False;
        doneWriting <= False;
        tile_counter <= 0;
    endrule

    // ===================================================================
    // RULE: derive_meta — compute extents from out_shape / tensor_shape
    // ===================================================================
    rule derive_meta if (opened && !metaReady && configured == CONFIGURED && !reconfiguring && active_op != IO_NONE);
        Vector#(8, UInt#(32)) ext = replicate(1);
        Vector#(8, Bool)      act = replicate(False);
        UInt#(4)              ld  = 0;
        UInt#(32)             tot = 1;

        Vector#(8, UInt#(32)) shape_src = (active_op == IO_AW_LINEAR || active_op == IO_AW_RANDOM) ? tensor_shape : out_shape;
        for (Integer d = 0; d < 8; d = d + 1) begin
            let osh = shape_src[d];
            Bool a = (osh != 0);
            act[d] = a;
            ext[d] = (osh != 0) ? osh : 1;
            if (a) begin
                ld  = ld + 1;
                tot = tot * ext[d];
            end
        end

        idxV      <= replicate(0);
        extent    <= ext;
        activeReg <= act;
        lastDim   <= ld;
        totalTiles <= tot;
        emitted   <= 0;

        case (active_op)
            IO_AW_LINEAR: totalNeeded <= prodActive(tensor_shape);
            IO_AW_RANDOM: begin
                let sr = toU32(scale_row);
                let sc = toU32(scale_col);
                sr_u      <= sr;
                sc_u      <= sc;
                blkTiles  <= sr * sc;
                totalNeeded <= prodActive(tensor_shape) * (sr * sc);
            end
            IO_AR_RANDOM: begin
                let sr = toU32(scale_row);
                let sc = toU32(scale_col);
                sr_u      <= sr;
                sc_u      <= sc;
                blkTiles  <= sr * sc;
            end
        endcase

        metaReady <= True;
    endrule

    // ===================================================================
    // RULE: compute — THE MULTIPLEXER (reader modes)
    // ===================================================================
    rule compute if (!reconfiguring && configured == CONFIGURED && opened && metaReady);
        case (active_op)
            // -------------------------------------------------------
            // AR_Linear: issue read request, wait for response, emit
            // -------------------------------------------------------
            IO_AR_LINEAR: begin
                if (!doneReading && !rd_req_pending) begin
                    let addr = addrOf(0, stride, idxV);
                    oc_rd_req_fifo.enq(pack(addr));
                    rd_req_pending <= True;
                end else if (rd_req_pending && oc_rd_rsp_fifo.notEmpty) begin
                    Tile tile = unpack(oc_rd_rsp_fifo.first);
                    let t = transposed ? transpose_tile(tile) : tile;
                    let st = stopOf(idxV, extent, activeReg, ragged, raggedExtents);

                    Bool atFinalPos = True;
                    for (Integer d = 0; d < 8; d = d + 1) begin
                        if (activeReg[d]) begin
                            UInt#(32) effExt = extent[d];
                            if (d > 0) begin
                                if (ragged[d-1]) effExt = min(effExt, raggedExtents[idxV[d-1]]);
                            end
                            atFinalPos = atFinalPos && (idxV[d] + 1 == effExt);
                        end
                    end

                    Bool willBeDone = ((st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) || atFinalPos);
                    EndToken end_token = willBeDone ? 1 : 0;

                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, my_stage + 1, end_token),
                        id: rg_id
                    };
                end
            end

            // -------------------------------------------------------
            // AR_Dynamic: pulse-triggered reader
            // -------------------------------------------------------
            IO_AR_DYNAMIC: begin
                if (!doneReading && !rd_req_pending
                    &&& demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .inner_tuple
                    &&& tpl_3(inner_tuple) == my_stage
                    &&& tpl_2(inner_tuple) >= rg_trigger_rank) begin
                    let addr = addrOf(0, stride, idxV);
                    oc_rd_req_fifo.enq(pack(addr));
                    rd_req_pending <= True;
                end else if (rd_req_pending && oc_rd_rsp_fifo.notEmpty
                    &&& demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .inner_tuple) begin
                    Tile tile = unpack(oc_rd_rsp_fifo.first);
                    let t = transposed ? transpose_tile(tile) : tile;
                    let st = stopOf(idxV, extent, activeReg, replicate(False), replicate(0));
                    let newEmitted = emitted + 1;
                    Bool isLast = (newEmitted == totalTiles);
                    StopToken new_st = isLast ? st + tpl_2(inner_tuple) - rg_trigger_rank : st;
                    EndToken end_token = (isLast && tpl_4(inner_tuple) == 1) ? 1 : 0;

                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile t, new_st, my_stage + 1, end_token),
                        id: rg_id
                    };
                end
            end

            // -------------------------------------------------------
            // AR_Random: address-driven reader
            // -------------------------------------------------------
            IO_AR_RANDOM: begin
                if (!haveReq
                    &&& demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .inner_tuple
                    &&& tpl_3(inner_tuple) == my_stage) begin
                    let {inner_data, st_val, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Scalar .s) begin
                        logicalAddr <= s;
                        blockBase   <= toU32(base_addr);
                        r_idx[0] <= 0; c_idx[0] <= 0;
                        haveReq <= True;
                        unit_accept[0].send();
                    end
                end

                if (haveReq && !rd_req_pending) begin
                    let line = physLine(blockBase, logicalAddr, sr_u, sc_u, r_idx[0], c_idx[0], transposed);
                    oc_rd_req_fifo.enq(pack(line));
                    rd_req_pending <= True;
                end else if (haveReq && rd_req_pending && oc_rd_rsp_fifo.notEmpty) begin
                    Tile tile = unpack(oc_rd_rsp_fifo.first);
                    let st = stopFor_random(r_idx[0], c_idx[0], sr_u, sc_u);
                    Bool isLast = (c_idx[0] + 1 == sc_u) && (r_idx[0] + 1 == sr_u);
                    EndToken end_token = isLast ? 1 : 0;
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, my_stage + 1, end_token),
                        id: rg_id
                    };
                end
            end

            // -------------------------------------------------------
            // SelectGen: sequential read of 64 selector tiles
            // -------------------------------------------------------
            IO_SELECT_GEN: begin
                if (!doneReading && !rd_req_pending && nextIdx < 64) begin
                    oc_rd_req_fifo.enq(pack(toU32(file_path_id) * 64 + toU32(nextIdx)));
                    rd_req_pending <= True;
                end else if (rd_req_pending && oc_rd_rsp_fifo.notEmpty && nextIdx < 64) begin
                    Tile tile = unpack(oc_rd_rsp_fifo.first);
                    StopToken st = (nextIdx == 63) ? 4 : 3;
                    EndToken end_token = (nextIdx == 63) ? 1 : 0;
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, my_stage + 1, end_token),
                        id: rg_id
                    };
                end
            end

            // -------------------------------------------------------
            // MetaDataGen: sequential read of 64 metadata tiles
            // -------------------------------------------------------
            IO_META_DATA_GEN: begin
                if (!doneReading && !rd_req_pending && nextIdx < 64) begin
                    oc_rd_req_fifo.enq(pack(toU32(file_path_id) * 64 + toU32(nextIdx)));
                    rd_req_pending <= True;
                end else if (rd_req_pending && oc_rd_rsp_fifo.notEmpty && nextIdx < 64) begin
                    Tile tile = unpack(oc_rd_rsp_fifo.first);
                    StopToken st = (nextIdx == 63) ? 4 : 3;
                    EndToken end_token = (nextIdx == 63) ? 1 : 0;
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile tile, st, my_stage + 1, end_token),
                        id: rg_id
                    };
                end
            end

            // -------------------------------------------------------
            // AW_Linear: consume tiles from input, write to off-chip
            // -------------------------------------------------------
            IO_AW_LINEAR: begin
                if (!doneWriting &&& demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st_val, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        let addr = seen;
                        oc_wr_fifo.enq(pack(IOOCWriteReq { addr: addr, data: tile }));
                        unit_accept[0].send();
                    end
                end
            end

            // -------------------------------------------------------
            // AW_Random: address-driven writer
            // -------------------------------------------------------
            IO_AW_RANDOM: begin
                if (!doneWriting && !aw_haveAddr) begin
                    if (demuxed_in[0] matches tagged Valid .msg
                        &&& msg.body matches tagged Tag_Inner .inner_tuple) begin
                        let {inner_data, st_val, inner_count, end_token} = inner_tuple;
                        if (inner_data matches tagged Tag_Scalar .addr) begin
                            aw_curAddr  <= unpack(zeroExtend(pack(addr)));
                            aw_haveAddr <= True;
                            aw_blkCount <= 0;
                            unit_accept[0].send();
                        end
                    end
                end else if (!doneWriting && aw_haveAddr) begin
                    if (demuxed_in[1] matches tagged Valid .msg
                        &&& msg.body matches tagged Tag_Inner .inner_tuple) begin
                        let {inner_data, st_val, inner_count, end_token} = inner_tuple;
                        if (inner_data matches tagged Tag_Tile .tile) begin
                            let row  = aw_blkCount / sc_u;
                            let col  = aw_blkCount % sc_u;
                            let base_u = toU32(base_addr);
                            UInt#(32) addr_u = aw_curAddr;
                            let line = base_u + (addr_u * blkTiles) + (row * sc_u) + col;
                            oc_wr_fifo.enq(pack(IOOCWriteReq { addr: line, data: tile }));
                            unit_accept[1].send();
                        end
                    end
                end
            end
        endcase
    endrule

    // ===================================================================
    // RULE: handle_ack — process output acknowledgments + state updates
    // ===================================================================
    rule handle_ack if (!reconfiguring && configured == CONFIGURED);
        case (active_op)
            IO_AR_LINEAR: begin
                if (output_acked[0] && rd_req_pending) begin
                    oc_rd_rsp_fifo.deq;
                    rd_req_pending <= False;
                    if (maybe_channel_inner_stream_end(unit_output[0]))
                        rg_outputs_end_token_acked[1] <= True;

                    let st = stopOf(idxV, extent, activeReg, ragged, raggedExtents);
                    Bool atFinalPos = True;
                    for (Integer d = 0; d < 8; d = d + 1) begin
                        if (activeReg[d]) begin
                            UInt#(32) effExt = extent[d];
                            if (d > 0) begin
                                if (ragged[d-1]) effExt = min(effExt, raggedExtents[idxV[d-1]]);
                            end
                            atFinalPos = atFinalPos && (idxV[d] + 1 == effExt);
                        end
                    end
                    Bool willBeDone = ((st == unpack(zeroExtend(pack(lastDim))) && lastDim != 0) || atFinalPos);
                    if (willBeDone)
                        doneReading <= True;
                    else begin
                        let nextV = bump(idxV, extent, activeReg, ragged, raggedExtents);
                        Bool wrappedAround = True;
                        for (Integer d = 0; d < 8; d = d + 1)
                            if (activeReg[d]) wrappedAround = wrappedAround && (nextV[d] == 0);
                        if (wrappedAround) doneReading <= True;
                        else idxV <= nextV;
                    end
                    tile_counter <= tile_counter + 1;
                end
            end

            IO_AR_DYNAMIC: begin
                if (output_acked[0] && rd_req_pending) begin
                    oc_rd_rsp_fifo.deq;
                    rd_req_pending <= False;
                    if (maybe_channel_inner_stream_end(unit_output[0]))
                        rg_outputs_end_token_acked[1] <= True;

                    let newEmitted = emitted + 1;
                    Bool isLast = (newEmitted == totalTiles);
                    if (isLast) begin
                        unit_accept[0].send();
                        emitted <= 0;
                        idxV <= replicate(0);
                    end else begin
                        emitted <= newEmitted;
                        idxV <= bump(idxV, extent, activeReg, replicate(False), replicate(0));
                    end
                end
            end

            IO_AR_RANDOM: begin
                if (output_acked[0] && rd_req_pending && haveReq) begin
                    oc_rd_rsp_fifo.deq;
                    rd_req_pending <= False;
                    if (maybe_channel_inner_stream_end(unit_output[0]))
                        rg_outputs_end_token_acked[1] <= True;

                    if (c_idx[1] + 1 < sc_u) begin
                        c_idx[1] <= c_idx[1] + 1;
                    end else begin
                        c_idx[1] <= 0;
                        if (r_idx[1] + 1 < sr_u) begin
                            r_idx[1] <= r_idx[1] + 1;
                        end else begin
                            haveReq <= False;
                        end
                    end
                end
            end

            IO_SELECT_GEN: begin
                if (output_acked[0] && rd_req_pending) begin
                    oc_rd_rsp_fifo.deq;
                    rd_req_pending <= False;
                    if (maybe_channel_inner_stream_end(unit_output[0]))
                        rg_outputs_end_token_acked[1] <= True;
                    nextIdx <= nextIdx + 1;
                    if (nextIdx + 1 >= 64) doneReading <= True;
                end
            end

            IO_META_DATA_GEN: begin
                if (output_acked[0] && rd_req_pending) begin
                    oc_rd_rsp_fifo.deq;
                    rd_req_pending <= False;
                    if (maybe_channel_inner_stream_end(unit_output[0]))
                        rg_outputs_end_token_acked[1] <= True;
                    nextIdx <= nextIdx + 1;
                    if (nextIdx + 1 >= 64) doneReading <= True;
                end
            end

            IO_AW_LINEAR: begin
                if (maybe_channel_inner_stream_end(demuxed_in[0]))
                    rg_outputs_end_token_acked[1] <= True;
                seen <= seen + 1;
                if (seen + 1 == totalNeeded) doneWriting <= True;
            end

            IO_AW_RANDOM: begin
                if (aw_haveAddr && aw_blkCount + 1 == blkTiles)
                    aw_haveAddr <= False;
                if (maybe_channel_inner_stream_end(demuxed_in[1]))
                    rg_outputs_end_token_acked[1] <= True;
                seen <= seen + 1;
                aw_blkCount <= aw_blkCount + 1;
                if (seen + 1 == totalNeeded) doneWriting <= True;
            end
        endcase
    endrule

    // ===================================================================
    // RULE: enqueue_outputs
    // ===================================================================
    rule enqueue_outputs if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .s &&& outputs[s].notFull &&& unit_output[i] matches tagged Valid .out) begin
                output_acked[i].send();
            end
        end

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (inputs[i].notEmpty) begin
                Bool not_for_unit_i = notForUnit(i);
                ChannelMessage cm_i = unpack(inputs[i].first);
                if (not_for_unit_i &&& outputs[i].notFull &&&
                    cm_i.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                    let to_enq = pack(ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: cm_i.id
                    });
                    outputs[i].enq(to_enq);
                    passed_through[i] <= True;
                end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_output[v] matches tagged Valid .out) begin
                    outputs[i].enq(pack(out));
                end else if (not_for_unit_i &&& outputs[i].notFull) begin
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_output[v] matches tagged Valid .out) begin
                outputs[i].enq(pack(out));
            end
        end
    endrule

    // ===================================================================
    // RULE: dequeue_inputs
    // ===================================================================
    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) to_deq = replicate(False);

        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (input_selector[logical] matches tagged Valid .phys &&& unit_accept[logical]) begin
                to_deq[phys] = True;
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if ((to_deq[i] || passed_through[i]) &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
        end
    endrule

    // ===================================================================
    // METHOD: set_new_config
    // ===================================================================
    method Action set_new_config(Maybe#(ReconfigurableIOUnitConfig) cfg, StreamID sid);
        reconfiguring.send();

        if (cfg matches tagged Valid .v) begin
            let {inp, outp} = decodeIOUnitIndices(v);
            input_selector  <= inp;
            output_selector <= outp;
        end else begin
            input_selector  <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end

        ActiveIOOp next_op = IO_NONE;
        ConfiguredState next_cfg = NOT_SELECTED;

        opened    <= False;
        metaReady <= False;
        rd_req_pending <= False;
        doneReading <= False;
        doneWriting <= False;
        seen <= 0;
        nextIdx <= 0;
        haveReq <= False;
        aw_haveAddr <= False;
        aw_blkCount <= 0;

        if (cfg matches tagged Valid .v) begin
            case (v) matches
                tagged Tag_AR_Linear .x: begin
                    next_op = IO_AR_LINEAR;
                    out_shape    <= x.out_shape;
                    stride       <= x.stride;
                    transposed   <= x.transposed;
                    file_path_id <= x.file_path_id;
                    ragged       <= x.ragged;
                    raggedExtents <= replicate(0);
                    rg_id <= GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_AR_Dynamic .x: begin
                    next_op = IO_AR_DYNAMIC;
                    out_shape       <= x.out_shape;
                    stride          <= x.stride;
                    transposed      <= x.transposed;
                    file_path_id    <= x.file_path_id;
                    rg_trigger_rank <= x.trigger_rank;
                    rg_id <= GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_AR_Random .x: begin
                    next_op = IO_AR_RANDOM;
                    transposed   <= x.transposed;
                    base_addr    <= x.base_addr;
                    file_path_id <= x.file_path_id;
                    scale_row    <= x.scale_row;
                    scale_col    <= x.scale_col;
                    r_idx[2] <= 0;
                    c_idx[2] <= 0;
                    rg_id <= GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_AW_Linear .x: begin
                    next_op = IO_AW_LINEAR;
                    tensor_shape <= x.tensor_shape;
                    file_path_id <= x.file_path_id;
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_AW_Random .x: begin
                    next_op = IO_AW_RANDOM;
                    tensor_shape <= x.tensor_shape;
                    base_addr    <= x.base_addr;
                    file_path_id <= x.file_path_id;
                    scale_row    <= x.scale_row;
                    scale_col    <= x.scale_col;
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_SelectGen .x: begin
                    next_op = IO_SELECT_GEN;
                    tensor_shape <= x.tensor_shape;
                    file_path_id <= x.file_path_id;
                    rg_id <= GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end

                tagged Tag_MetaDataGen .x: begin
                    next_op = IO_META_DATA_GEN;
                    tensor_shape <= x.tensor_shape;
                    file_path_id <= x.file_path_id;
                    rg_id <= GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = CONFIGURED;
                    rg_outputs_end_token_acked[0] <= False;
                end
            endcase
        end else begin
            rg_outputs_end_token_acked[0] <= True;
        end

        active_op  <= next_op;
        configured <= next_cfg;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

    interface oc_rd_req = toGet(oc_rd_req_fifo);
    interface oc_rd_rsp = toPut(oc_rd_rsp_fifo);
    interface oc_wr     = toGet(oc_wr_fifo);
endmodule
