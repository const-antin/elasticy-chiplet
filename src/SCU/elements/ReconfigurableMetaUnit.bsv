import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import FShow::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMETAUNIT `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args `else `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args `endif

typedef enum {
    OP_NONE,
    OP_BROADCAST,
    OP_COUNTER,
    OP_FLATTEN,
    OP_PARTITION,
    OP_PRINTER,
    OP_PROMOTE,
    OP_REASSEMBLE,
    OP_REPEAT_STATIC,
    OP_ACCUM_RETILE,
    OP_TILED_RESHAPE,
    OP_TILED_RETILE_STREAMIFY
} ActiveOp deriving (Bits, Eq, FShow);

interface ReconfigurableMetaUnit_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv_inputs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessageBits)) send_outputs;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);

    (* always_ready *)
    method Bool active();
endinterface

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    // ===================================================================
    // Input/Output selectors (physical <-> logical port mapping)
    // ===================================================================
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector  <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // ===================================================================
    //  THE OUTPUT MULTIPLEXER
    //
    //  ONE Wire#(Maybe#(ChannelMessage)) per output port.
    //  Only the active operator writes to it per cycle.
    //
    //  ┌─────────────────────────────────────────────────────┐
    //  │ demuxed_in[0] ──┐                                   │
    //  │ demuxed_in[1] ──┼── case(active_op) ──► unit_output[i]
    //  │ demuxed_in[2] ──┤   + operator_state                │
    //  │ demuxed_in[3] ──┘                                   │
    //  └─────────────────────────────────────────────────────┘
    // ===================================================================
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) demuxed_in  <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) unit_output <- replicateM(mkDWire(tagged Invalid));

    Vector#(NUM_PORTS, PulseWire) output_acked <- replicateM(mkPulseWire);
    Vector#(NUM_PORTS, PulseWire) unit_accept <- replicateM(mkPulseWireOR);

    PulseWire activityWire <- mkPulseWireOR;

    // ===================================================================
    // Operator identity + configuration state
    // ===================================================================
    Reg#(ActiveOp)        active_op  <- mkConfigReg(OP_NONE);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    // Shared config parameter: rank (Flatten, Promote, AccumRetile)
    Reg#(StopToken) op_rank <- mkRegU;

    // ===================================================================
    // Per-operator state registers
    // ===================================================================

    // -- Broadcast (static multi-output tracking) --
    Reg#(Vector#(NUM_PORTS, Bool)) bc_active_outputs <- mkReg(replicate(False));

    // -- Shared multi-output dequeued vector (Broadcast + Partition) --
    Vector#(NUM_PORTS, Reg#(Bool)) multiout_dequeued <- replicateM(mkConfigReg(False));

    // -- Partition --
    Reg#(UInt#(TLog#(MAX_PARTITION))) pt_min_sel_idx <- mkReg(0);
    RWire#(Vector#(NUM_PORTS, Bool)) pt_dynamic_active <- mkRWire;

    // -- Reassemble --
    Reg#(UInt#(TLog#(NUM_PORTS))) ra_num_inputs <- mkReg(0);
    Reg#(UInt#(8)) ra_idx_lo <- mkReg(0);
    Reg#(UInt#(8)) ra_idx_hi <- mkReg(0);
    Reg#(Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION)))) ra_partition_indices <- mkReg(replicate(0));
    Wire#(Maybe#(UInt#(TLog#(NUM_PORTS)))) ra_next_port <- mkDWire(tagged Invalid);

    // -- RepeatStatic --
    Reg#(UInt#(8))       rs_num_repeats <- mkRegU;
    Reg#(Maybe#(UInt#(8))) rs_count     <- mkReg(tagged Invalid);
    Wire#(Maybe#(UInt#(8))) rs_next_count <- mkDWire(tagged Invalid);

    // -- AccumRetile --
    Reg#(Tile) ar_acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) ar_col_ptr <- mkReg(0);
    RWire#(Tile) ar_next_acc <- mkRWire;
    RWire#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) ar_next_col_ptr <- mkRWire;

    // -- TiledReshape --
    Reg#(UInt#(8)) tr_chunk_size <- mkRegU;
    Reg#(UInt#(8)) tr_num_cols   <- mkRegU;
    Reg#(UInt#(8)) tr_num_rows   <- mkRegU;
    Reg#(Maybe#(Scalar)) tr_pad_value <- mkRegU;
    Reg#(UInt#(8)) tr_count_this_rank <- mkRegU;
    Reg#(UInt#(8)) tr_row_this_rank   <- mkRegU;
    Reg#(UInt#(8)) tr_col_this_rank   <- mkRegU;
    Reg#(Bool)     tr_started_padding <- mkRegU;
    RWire#(UInt#(8)) tr_next_count <- mkRWire;
    RWire#(UInt#(8)) tr_next_row   <- mkRWire;
    RWire#(UInt#(8)) tr_next_col   <- mkRWire;
    RWire#(Bool)     tr_next_deq_input      <- mkRWire;
    RWire#(Bool)     tr_next_started_padding <- mkRWire;

    // -- TiledRetileStreamify --
    Reg#(Bool) trs_filter_mask <- mkRegU;
    Reg#(Bool) trs_split_row   <- mkRegU;
    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) trs_col_idx[2] <- mkCReg(2, 0);
    Wire#(Maybe#(UInt#(TAdd#(TLog#(TILE_SIZE), 1)))) trs_next_col_idx <- mkDWire(tagged Invalid);

    // -- Counter --
    Reg#(Maybe#(UInt#(16))) ct_cur_idx[2] <- mkCReg(2, tagged Invalid);
    Wire#(Maybe#(UInt#(16))) ct_next_idx  <- mkDWire(tagged Invalid);
    Reg#(Maybe#(UInt#(16))) ct_max_idx    <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) ct_my_id   <- mkReg(tagged Invalid);

    // ===================================================================
    // Reassemble helpers (inlined from Reassemble.bsv)
    // ===================================================================
    function Maybe#(UInt#(8)) firstOne128(Bit#(128) x);
        let rv = tagged Invalid;
        if (x != 0) begin
            UInt#(8) pos = 0;
            Bit#(64) w64 = (x[127:64] != 0) ? x[127:64] : x[63:0];
            if (x[127:64] != 0) pos = pos + 64;
            Bit#(32) w32 = (w64[63:32] != 0) ? w64[63:32] : w64[31:0];
            if (w64[63:32] != 0) pos = pos + 32;
            Bit#(16) w16 = (w32[31:16] != 0) ? w32[31:16] : w32[15:0];
            if (w32[31:16] != 0) pos = pos + 16;
            Bit#(8)  w8  = (w16[15:8]  != 0) ? w16[15:8]  : w16[7:0];
            if (w16[15:8] != 0) pos = pos + 8;
            Bit#(4)  w4  = (w8[7:4]    != 0) ? w8[7:4]    : w8[3:0];
            if (w8[7:4] != 0) pos = pos + 4;
            Bit#(2)  w2  = (w4[3:2]    != 0) ? w4[3:2]    : w4[1:0];
            if (w4[3:2] != 0) pos = pos + 2;
            if (w2[1]   != 0) pos = pos + 1;
            rv = tagged Valid pos;
        end
        return rv;
    endfunction

    function UInt#(TLog#(NUM_PORTS)) findLocalInputPort(
        UInt#(8) sel_pos,
        UInt#(8) idx_lo_val,
        UInt#(8) idx_hi_val,
        UInt#(TLog#(NUM_PORTS)) num_inputs_val,
        Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices_val
    );
        UInt#(TLog#(NUM_PORTS)) rv = 0;
        if (sel_pos >= idx_lo_val &&& sel_pos <= idx_hi_val) begin
            UInt#(8) bucket_lo = 0;
            UInt#(8) bucket_hi = 0;
            Bool bucket_found = False;
            for (UInt#(32) b = 0; b < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); b = b + 1) begin
                if (b < unpack(extend(pack(num_inputs_val)))) begin
                    if (b == 0) begin
                        bucket_lo = idx_lo_val;
                    end else begin
                        UInt#(7) temp = partition_indices_val[b - 1];
                        bucket_lo = unpack(zeroExtend(pack(temp)));
                    end
                    if (truncate(b) == unpack(pack(num_inputs_val)) - 1) begin
                        bucket_hi = idx_hi_val;
                    end else begin
                        bucket_hi = unpack(zeroExtend(pack(partition_indices_val[b] - 1)));
                    end
                    if (!bucket_found &&& sel_pos >= bucket_lo &&& sel_pos <= bucket_hi) begin
                        bucket_found = True;
                        rv = truncate(b);
                    end
                end
            end
        end
        return rv;
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (
                input_selector[i] matches tagged Valid .v &&&
                v == fromInteger(idx)
                &&& inputs[idx].notEmpty
                &&& inputs[idx].first.body matches tagged Tag_Inner .inner_tuple
                &&& isValid(my_id)
                &&& inputs[idx].first.id.sid == my_id.Valid.sid
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
                )
                begin
                r = False;
            end
        end
        return r;
    endfunction

    // ===================================================================
    // RULE: attach_inputs — demux physical FIFOs to logical ports
    // ===================================================================
    rule attach_inputs if (!reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_in[i] <= tagged Valid inputs[v].first;
                end
            end
        end
    endrule

    // ===================================================================
    // RULE: compute — THE MULTIPLEXER
    //
    // For each output port i, the case branch determines:
    //   1. Which demuxed_in[j] to read    (mux select)
    //   2. What transformation to apply    (operator logic)
    //   3. Whether to produce output at all (validity)
    //
    // Only one branch executes per cycle (active_op is exclusive).
    // ===================================================================
    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        case (active_op)
            OP_FLATTEN: begin
                if (demuxed_in[0] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .t) begin
                    let {d, st, cnt, et} = t;
                    StopToken out_st;
                    if (st == op_rank)     out_st = st - 1;
                    else if (st > op_rank) out_st = st - 1;
                    else                   out_st = st;
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(d, out_st, cnt + 1, et),
                        id: msg.id
                    };
                    activityWire.send();
                end
            end

            OP_PROMOTE: begin
                if (demuxed_in[0] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .t) begin
                    let {d, st, cnt, et} = t;
                    let out_st = (st >= op_rank) ? st + 1 : st;
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(d, out_st, cnt + 1, et),
                        id: msg.id,
                        ctr: msg.ctr
                    };
                end
            end

            OP_BROADCAST: begin
                if (demuxed_in[0] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .t) begin
                    let {d, st, cnt, et} = t;
                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (bc_active_outputs[i] &&& !multiout_dequeued[i]) begin
                            unit_output[i] <= tagged Valid ChannelMessage {
                                body: tagged Tag_Inner tuple4(d, st, cnt + 1, et),
                                id: msg.id
                            };
                        end
                    end
                end
            end

            OP_PARTITION: begin
                if (demuxed_in[0] matches tagged Valid .sel_msg
                    &&& sel_msg.body matches tagged Tag_Inner .st
                    &&& tpl_1(st) matches tagged Tag_Tile .selector
                    &&& demuxed_in[1] matches tagged Valid .data_msg
                    &&& data_msg.body matches tagged Tag_Inner .dt) begin

                    Bit#(128) sel_mask = truncate(selector);
                    Bit#(NUM_PORTS) local_mask = truncate(sel_mask >> pt_min_sel_idx);
                    pt_dynamic_active.wset(unpack(local_mask));

                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (local_mask[i] == 1) begin
                            unit_output[i] <= tagged Valid ChannelMessage {
                                body: tagged Tag_Inner tuple4(tpl_1(dt), tpl_2(dt), tpl_3(dt) + 1, tpl_4(dt)),
                                id: data_msg.id
                            };
                        end
                    end
                end
            end

            OP_REASSEMBLE: begin
                if (demuxed_in[0] matches tagged Valid .sel_msg
                    &&& sel_msg.body matches tagged Tag_Inner .st
                    &&& tpl_1(st) matches tagged Tag_Tile .selector) begin

                    let sel_mask = truncate(selector);
                    let m_sel_pos = firstOne128(sel_mask);
                    if (m_sel_pos matches tagged Valid .sel_pos) begin
                        let np = findLocalInputPort(truncate(sel_pos), ra_idx_lo, ra_idx_hi, ra_num_inputs, ra_partition_indices);
                        ra_next_port <= tagged Valid np;
                        let data_port = np + 1;
                        if (demuxed_in[data_port] matches tagged Valid .msg
                            &&& msg.body matches tagged Tag_Inner .t) begin
                            let {d, s, cnt, et} = t;
                            unit_output[0] <= tagged Valid ChannelMessage {
                                body: tagged Tag_Inner tuple4(d, s, cnt + 1, et),
                                id: msg.id
                            };
                        end
                    end
                end
            end

            OP_REPEAT_STATIC: begin
                if (rs_count matches tagged Valid .c &&& c < unpack(pack(rs_num_repeats))) begin
                    if (demuxed_in[0] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .t) begin
                        let {d, st, cnt, et} = t;
                        Data to_send = d;
                        StopToken out_st = st + 1;
                        EndToken out_et = et;

                        if (c == unpack(pack(rs_num_repeats)) - 1) begin
                            if (to_send matches tagged Tag_Ref .r)
                                to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                            out_st = st + 1;
                            out_et = et;
                        end else begin
                            if (to_send matches tagged Tag_Ref .r)
                                to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                            out_st = 0;
                            out_et = 0;
                        end

                        unit_output[0] <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(to_send, out_st, cnt + 1, out_et),
                            id: msg.id
                        };
                        rs_next_count <= tagged Valid (c + 1);
                        activityWire.send();
                    end
                end
            end

            OP_ACCUM_RETILE: begin
                if (demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .t) begin
                    let {d, st, cnt, et} = t;
                    if (d matches tagged Tag_Tile .tile) begin
                        let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
                        let novel = tile << (fromInteger(shift) * ar_col_ptr);
                        let newtile = ar_acc | novel;

                        Bool is_last = (ar_col_ptr + 1 == fromInteger(valueOf(TILE_SIZE))) || (st >= op_rank);

                        if (is_last) begin
                            let out_rank = st - op_rank;
                            unit_output[0] <= tagged Valid ChannelMessage {
                                body: tagged Tag_Inner tuple4(tagged Tag_Tile newtile, out_rank, cnt + 1, et),
                                id: msg.id
                            };
                            ar_next_col_ptr.wset(0);
                            ar_next_acc.wset(0);
                        end else begin
                            ar_next_col_ptr.wset(ar_col_ptr + 1);
                            ar_next_acc.wset(newtile);
                            unit_accept[0].send();
                        end
                    end
                end
            end

            OP_TILED_RESHAPE: begin
                if (demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner {.inner_data, .st, .cnt, .et}) begin

                    if (st == 0 || st == 1) begin
                        tr_next_deq_input.wset(True);
                        unit_output[0] <= tagged Valid ChannelMessage {body: msg.body, id: msg.id};
                        tr_next_col.wset(tr_col_this_rank + 1 == tr_num_cols ? 0 : tr_col_this_rank + 1);
                        tr_next_row.wset(st == 1 ? tr_row_this_rank + 1 : tr_row_this_rank);
                    end else if (st == 2 &&& et == 0) begin
                        tr_next_deq_input.wset(True);
                        tr_next_row.wset(0);
                        tr_next_col.wset(0);
                        let st_;
                        if (tr_count_this_rank + 1 == tr_chunk_size) begin
                            st_ = st + 1;
                            tr_next_count.wset(0);
                        end else begin
                            st_ = st;
                            tr_next_count.wset(tr_count_this_rank + 1);
                        end
                        unit_output[0] <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(inner_data, st_, cnt + 1, et),
                            id: msg.id
                        };
                    end else if (st > 2 || et > 0) begin
                        if (!tr_started_padding) begin
                            if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 == tr_num_rows && tr_count_this_rank + 1 == tr_chunk_size) begin
                                tr_next_deq_input.wset(True);
                                tr_next_col.wset(0);
                                tr_next_row.wset(0);
                                tr_next_count.wset(0);
                                unit_output[0] <= tagged Valid ChannelMessage {
                                    body: tagged Tag_Inner tuple4(inner_data, st + 1, cnt + 1, et),
                                    id: msg.id
                                };
                            end else begin
                                tr_next_started_padding.wset(True);
                                if (tr_col_this_rank + 1 < tr_num_cols) begin
                                    tr_next_col.wset(tr_col_this_rank + 1);
                                end else if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 < tr_num_rows) begin
                                    tr_next_col.wset(0);
                                    tr_next_row.wset(tr_row_this_rank + 1);
                                end else if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 == tr_num_rows) begin
                                    tr_next_col.wset(0);
                                    tr_next_row.wset(0);
                                    tr_next_count.wset(tr_count_this_rank + 1);
                                end
                                unit_output[0] <= tagged Valid ChannelMessage {
                                    body: tagged Tag_Inner tuple4(inner_data, 2, cnt + 1, 0),
                                    id: msg.id
                                };
                            end
                        end else begin
                            if (tr_started_padding &&& tr_pad_value matches tagged Valid .v) begin
                                let bv_packed = pack(replicate(tr_pad_value.Valid));
                                let pad = tagged Tag_Tile bv_packed;
                                if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 == tr_num_rows && tr_count_this_rank + 1 == tr_chunk_size) begin
                                    tr_next_deq_input.wset(True);
                                    tr_next_started_padding.wset(False);
                                    unit_output[0] <= tagged Valid ChannelMessage {
                                        body: tagged Tag_Inner tuple4(pad, st + 1, cnt + 1, et),
                                        id: msg.id
                                    };
                                    tr_next_col.wset(0);
                                    tr_next_row.wset(0);
                                    tr_next_count.wset(0);
                                end else if (tr_col_this_rank + 1 < tr_num_cols) begin
                                    unit_output[0] <= tagged Valid ChannelMessage {
                                        body: tagged Tag_Inner tuple4(pad, 0, cnt + 1, 0),
                                        id: msg.id
                                    };
                                    tr_next_col.wset(tr_col_this_rank + 1);
                                end else if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 < tr_num_rows) begin
                                    unit_output[0] <= tagged Valid ChannelMessage {
                                        body: tagged Tag_Inner tuple4(pad, 1, cnt + 1, 0),
                                        id: msg.id
                                    };
                                    tr_next_col.wset(0);
                                    tr_next_row.wset(tr_row_this_rank + 1);
                                end else if (tr_col_this_rank + 1 == tr_num_cols && tr_row_this_rank + 1 == tr_num_rows) begin
                                    unit_output[0] <= tagged Valid ChannelMessage {
                                        body: tagged Tag_Inner tuple4(pad, 2, cnt + 1, 0),
                                        id: msg.id
                                    };
                                    tr_next_col.wset(0);
                                    tr_next_row.wset(0);
                                    tr_next_count.wset(tr_count_this_rank + 1);
                                end else begin
                                    $display("FATAL: Reshape: Invalid case");
                                    $finish(-1);
                                end
                            end
                        end
                    end else begin
                        $display("FATAL: Reshape: Invalid case");
                        $finish(-1);
                    end
                end
            end

            OP_TILED_RETILE_STREAMIFY: begin
                if (demuxed_in[0] matches tagged Valid .msg
                    &&& msg.body matches tagged Tag_Inner .t
                    &&& tpl_3(t) == unpack(zeroExtend(id))) begin
                    let {d, st, cnt, et} = t;
                    if (d matches tagged Tag_Tile .in_tile) begin
                        StopToken out_st = st;
                        if (et == 1) begin
                            trs_next_col_idx <= tagged Valid 0;
                        end else if (st >= 2) begin
                            trs_next_col_idx <= tagged Valid 0;
                        end else if (st == 1) begin
                            trs_next_col_idx <= tagged Valid ((trs_col_idx[1] + 1) % fromInteger(valueOf(TILE_SIZE)));
                            out_st = st + 1;
                        end else begin
                            trs_next_col_idx <= tagged Valid trs_col_idx[1];
                        end

                        let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
                        UInt#(32) bits_hi = (extend(trs_col_idx[1]) + 1) * scalar_sz - 1;
                        UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
                        Tile row = in_tile[bits_hi : bits_lo];

                        unit_output[0] <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple4(tagged Tag_Tile row, out_st, cnt + 1, et),
                            id: msg.id
                        };
                    end
                end
            end

            OP_COUNTER: begin
                if (isValid(ct_max_idx) &&& isValid(ct_cur_idx[0]) &&& ct_cur_idx[0].Valid < ct_max_idx.Valid) begin
                    StopToken st = (ct_cur_idx[0].Valid + 1 == ct_max_idx.Valid) ? 1 : 0;
                    GlobalPortID gen_id = isValid(ct_my_id) ? ct_my_id.Valid
                        : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
                    unit_output[0] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(
                            tagged Tag_Tile extend(pack(ct_cur_idx[0].Valid)),
                            st,
                            unpack(zeroExtend(id)) + 1,
                            truncate(pack(st))),
                        id: gen_id
                    };
                    ct_next_idx <= tagged Valid (ct_cur_idx[0].Valid + 1);
                end
            end

            OP_PRINTER: begin
                if (demuxed_in[0] matches tagged Valid .msg &&& msg.body matches tagged Tag_Inner .t) begin
                    let time_val <- get_time();
                    $display("[CC: %d] Printer received message: ", time_val, fshow(msg));
                    activityWire.send();
                    unit_accept[0].send();
                end
            end
        endcase
    endrule

    // ===================================================================
    // RULE: enqueue_outputs
    // ===================================================================
    rule enqueue_outputs if (!reconfiguring);
        // Signal ack for each output port with valid data whose target FIFO can accept
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .s &&& outputs[s].notFull &&& unit_output[i] matches tagged Valid .out) begin
                output_acked[i].send();
            end
        end

        // Build inverse mapping: physical output index -> logical output index
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        // Enqueue to physical output FIFOs (operator outputs + passthrough)
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_output[v] matches tagged Valid .out) begin
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& notForUnit(i) &&& outputs[i].notFull) begin
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inputs[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                    let to_enq = pack(ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: cm_i.id
                    });
                    outputs[i].enq(to_enq);
                    passed_through[i] <= True;
                end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                    ack();
                    outputs[i].enq(out);
                end else if (not_for_unit_i &&& outputs[i].notFull) begin
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end
        end
    endrule

    // ===================================================================
    // RULE: handle_ack — translate output acks to input accepts + state
    // ===================================================================
    rule handle_ack if (!reconfiguring &&& configured == CONFIGURED);
        case (active_op)
            OP_FLATTEN: begin
                if (output_acked[0]) begin
                    unit_accept[0].send();
                end
            end

            OP_PROMOTE: begin
                if (output_acked[0]) begin
                    unit_accept[0].send();
                    activityWire.send();
                end
            end

            OP_BROADCAST: begin
                Bool all_done = True;
                for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    if (bc_active_outputs[i]) begin
                        all_done = all_done && (output_acked[i] || multiout_dequeued[i]);
                    end
                end

                Bool any_acked = False;
                for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    if (output_acked[i]) any_acked = True;
                end
                if (any_acked) activityWire.send();

                if (all_done) unit_accept[0].send();
                if (all_done) begin
                    function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                    mapM_(set_false, multiout_dequeued);
                end else begin
                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (bc_active_outputs[i]) begin
                            multiout_dequeued[i] <= output_acked[i] || multiout_dequeued[i];
                        end
                    end
                end
            end

            OP_PARTITION: begin
                if (pt_dynamic_active.wget() matches tagged Valid .active) begin
                    Bool all_done = True;
                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (active[i]) begin
                            all_done = all_done && (output_acked[i] || multiout_dequeued[i]);
                        end
                    end

                    Bool any_acked = False;
                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (output_acked[i]) any_acked = True;
                    end
                    if (any_acked) activityWire.send();

                    if (all_done) unit_accept[0].send();
                    if (all_done) unit_accept[1].send();
                    if (all_done) begin
                        function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                        mapM_(set_false, multiout_dequeued);
                    end else begin
                        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                            if (active[i]) begin
                                multiout_dequeued[i] <= output_acked[i] || multiout_dequeued[i];
                            end
                        end
                    end
                end
            end

            OP_REASSEMBLE: begin
                if (output_acked[0]) begin
                    unit_accept[0].send();
                    if (ra_next_port matches tagged Valid .p &&& p + 1 != 0) begin
                        unit_accept[p + 1].send();
                    end
                    activityWire.send();
                end
            end

            OP_REPEAT_STATIC: begin
                if (output_acked[0]) begin
                    if (rs_next_count matches tagged Valid .c &&& c == unpack(pack(rs_num_repeats))) begin
                        rs_count <= tagged Valid 0;
                        unit_accept[0].send();
                    end else if (isValid(rs_next_count)) begin
                        rs_count <= rs_next_count;
                    end
                end
            end

            OP_ACCUM_RETILE: begin
                if (output_acked[0]) begin
                    unit_accept[0].send();
                    activityWire.send();
                end
            end

            OP_TILED_RESHAPE: begin
                if (output_acked[0]) begin
                    activityWire.send();
                    if (tr_next_deq_input.wget() matches tagged Valid .v)
                        if (v) unit_accept[0].send();
                    if (tr_next_count.wget() matches tagged Valid .v)
                        tr_count_this_rank <= v;
                    if (tr_next_row.wget() matches tagged Valid .v)
                        tr_row_this_rank <= v;
                    if (tr_next_col.wget() matches tagged Valid .v)
                        tr_col_this_rank <= v;
                    if (tr_next_started_padding.wget() matches tagged Valid .v)
                        tr_started_padding <= v;
                end
            end

            OP_TILED_RETILE_STREAMIFY: begin
                if (output_acked[0]) begin
                    if (trs_next_col_idx matches tagged Valid .v) begin
                        trs_col_idx[1] <= v;
                        unit_accept[0].send();
                        activityWire.send();
                    end
                end
            end

            OP_COUNTER: begin
                if (output_acked[0]) begin
                    if (ct_next_idx matches tagged Valid .v) begin
                        ct_cur_idx[1] <= ct_next_idx;
                    end
                    activityWire.send();
                end
            end

            OP_PRINTER: begin
                // Accept handled directly in compute (immediate sink)
            end
        endcase
    endrule

    // AccumRetile deferred state update
    rule update_ar_state if (active_op == OP_ACCUM_RETILE &&& !reconfiguring);
        if (ar_next_acc.wget() matches tagged Valid .v)     ar_acc     <= v;
        if (ar_next_col_ptr.wget() matches tagged Valid .v) ar_col_ptr <= v;
        if (ar_next_acc.wget() matches tagged Valid .*) activityWire.send();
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
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();

        if (new_config matches tagged Valid .cfg) begin
            let {inp, outp} = decodeMetaUnitIndices(cfg);
            input_selector  <= inp;
            output_selector <= outp;
        end else begin
            input_selector  <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end

        let prev_configured = configured;
        let prev_op = active_op;
        Maybe#(ReconfigurableMetaUnitState) old_state = tagged Invalid;

        // ---- Save old state from previously active operator ----
        if (prev_configured == CONFIGURED) begin
            case (prev_op)
                OP_BROADCAST:              old_state = tagged Valid tagged Tag_Broadcast     BroadcastState     { dequeued: readVReg(multiout_dequeued) };
                OP_COUNTER:                if (isValid(ct_cur_idx[0])) old_state = tagged Valid tagged Tag_Counter CounterState { cur: ct_cur_idx[0].Valid };
                OP_FLATTEN:                old_state = tagged Valid tagged Tag_Flatten       FlattenState       {};
                OP_PARTITION:              old_state = tagged Valid tagged Tag_Partition     PartitionState     { dequeued: readVReg(multiout_dequeued) };
                OP_PRINTER:                old_state = tagged Valid tagged Tag_Printer       PrinterState       {};
                OP_PROMOTE:                old_state = tagged Valid tagged Tag_Promote       PromoteState       {};
                OP_REASSEMBLE:             old_state = tagged Valid tagged Tag_Reassemble    ReassembleState    {};
                OP_REPEAT_STATIC:          if (rs_count matches tagged Valid .c) old_state = tagged Valid tagged Tag_RepeatStatic RepeatStaticState { count: c };
                OP_ACCUM_RETILE:           old_state = tagged Valid tagged Tag_AccumRetile   AccumRetileState   { acc: ar_acc, col_ptr: ar_col_ptr };
                OP_TILED_RESHAPE:          old_state = tagged Valid tagged Tag_TiledReshape  TiledReshapeState  { col_this_rank: tr_col_this_rank, count_this_rank: tr_count_this_rank, row_this_rank: tr_row_this_rank, started_padding: tr_started_padding };
                OP_TILED_RETILE_STREAMIFY: old_state = tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyState { col_idx: trs_col_idx[0] };
            endcase
        end

        // ---- Load new config ----
        ActiveOp next_op = OP_NONE;
        ConfiguredState next_cfg = NOT_SELECTED;

        if (new_config matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Broadcast .x: begin
                    next_op = OP_BROADCAST;
                    Vector#(NUM_PORTS, Bool) local_active = replicate(False);
                    UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
                    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                        if (x.output_idx[i] matches tagged Valid .v2 &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                            local_active[count] = True;
                            count = count + 1;
                        end
                    end
                    bc_active_outputs <= local_active;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Counter .x: begin
                    next_op = OP_COUNTER;
                    ct_max_idx <= tagged Valid x.max;
                    ct_my_id  <= tagged Valid GlobalPortID { sid: sid, pid: x.output_idx };
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Flatten .x: begin
                    next_op  = OP_FLATTEN;
                    op_rank  <= x.rank;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Partition .x: begin
                    next_op       = OP_PARTITION;
                    pt_min_sel_idx <= x.min_sel_idx;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Printer .x: begin
                    next_op  = OP_PRINTER;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Promote .x: begin
                    next_op  = OP_PROMOTE;
                    op_rank  <= x.rank;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_Reassemble .x: begin
                    next_op = OP_REASSEMBLE;
                    ra_partition_indices <= x.partition_indices;
                    ra_num_inputs        <= x.num_inputs;
                    ra_idx_lo            <= x.idx_lo;
                    ra_idx_hi            <= x.idx_hi;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_RepeatStatic .x: begin
                    next_op       = OP_REPEAT_STATIC;
                    rs_num_repeats <= x.num_repeats;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_AccumRetile .x: begin
                    next_op  = OP_ACCUM_RETILE;
                    op_rank  <= x.rank;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_TiledReshape .x: begin
                    next_op       = OP_TILED_RESHAPE;
                    tr_chunk_size <= x.chunk_size;
                    tr_num_cols   <= x.num_cols;
                    tr_num_rows   <= x.num_rows;
                    tr_pad_value  <= x.pad_value;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end

                tagged Tag_RetileStreamify .x: begin
                    next_op         = OP_TILED_RETILE_STREAMIFY;
                    trs_filter_mask <= x.filter_mask;
                    trs_split_row   <= x.split_row;
                    next_cfg = SELECTED_BUT_NOT_CONFIGURED;
                end
            endcase
        end

        // Counter state always resets on any reconfig (mirrors original behavior)
        ct_cur_idx[0] <= tagged Invalid;
        if (next_op != OP_COUNTER) begin
            ct_max_idx <= tagged Invalid;
        end

        active_op  <= next_op;
        configured <= next_cfg;
        return old_state;
    endmethod

    // ===================================================================
    // METHOD: set_state
    // ===================================================================
    method Action set_state(Maybe#(ReconfigurableMetaUnitState) state);
        reconfiguring.send();
        if (state matches tagged Valid .v &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            case (v) matches
                tagged Tag_Broadcast .x: begin
                    function Action set_reg(Tuple2#(Reg#(Bool), Bool) p) = action tpl_1(p) <= tpl_2(p); endaction;
                    mapM_(set_reg, zip(multiout_dequeued, x.dequeued));
                    configured <= CONFIGURED;
                end
                tagged Tag_Counter .x: begin
                    ct_cur_idx[0] <= tagged Valid x.cur;
                    configured <= CONFIGURED;
                end
                tagged Tag_Flatten .*:     configured <= CONFIGURED;
                tagged Tag_Partition .x: begin
                    function Action set_reg(Tuple2#(Reg#(Bool), Bool) p) = action tpl_1(p) <= tpl_2(p); endaction;
                    mapM_(set_reg, zip(multiout_dequeued, x.dequeued));
                    configured <= CONFIGURED;
                end
                tagged Tag_Printer .*:     configured <= CONFIGURED;
                tagged Tag_Promote .*:     configured <= CONFIGURED;
                tagged Tag_Reassemble .*:  configured <= CONFIGURED;
                tagged Tag_RepeatStatic .x: begin
                    rs_count <= tagged Valid x.count;
                    configured <= CONFIGURED;
                end
                tagged Tag_AccumRetile .x: begin
                    ar_acc     <= x.acc;
                    ar_col_ptr <= x.col_ptr;
                    configured <= CONFIGURED;
                end
                tagged Tag_TiledReshape .x: begin
                    tr_col_this_rank   <= x.col_this_rank;
                    tr_count_this_rank <= x.count_this_rank;
                    tr_row_this_rank   <= x.row_this_rank;
                    tr_started_padding <= x.started_padding;
                    configured <= CONFIGURED;
                end
                tagged Tag_RetileStreamify .x: begin
                    trs_col_idx[0] <= x.col_idx;
                    configured <= CONFIGURED;
                end
            endcase
        end
    endmethod

    // ===================================================================
    // METHOD: set_default_config
    // ===================================================================
    method Action set_default_config();
        reconfiguring.send();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            case (active_op)
                OP_BROADCAST: begin
                    function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                    mapM_(set_false, multiout_dequeued);
                end
                OP_COUNTER: begin
                    ct_cur_idx[0] <= tagged Valid 0;
                end
                OP_PARTITION: begin
                    function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
                    mapM_(set_false, multiout_dequeued);
                end
                OP_REPEAT_STATIC: begin
                    rs_count <= tagged Valid 0;
                end
                OP_ACCUM_RETILE: begin
                    ar_acc     <= 0;
                    ar_col_ptr <= 0;
                end
                OP_TILED_RESHAPE: begin
                    tr_col_this_rank   <= 0;
                    tr_count_this_rank <= 0;
                    tr_row_this_rank   <= 0;
                    tr_started_padding <= False;
                end
                OP_TILED_RETILE_STREAMIFY: begin
                    trs_col_idx[0] <= 0;
                end
            endcase
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule
