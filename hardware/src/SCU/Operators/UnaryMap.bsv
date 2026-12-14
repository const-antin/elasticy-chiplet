
import Types::*;
import ALU::*;
import Assert::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import Configs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;
import Connectable::*;
`ifdef PIPELINE_ALUS
import PipelinedReduction::*;
import PipelinedBF16::*;
`endif
`ifndef SYNTHESIS
import PathForId::*;
`endif

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_UNARYMAP 0
`define DEBUG_UNARYMAP_DISPLAY(args) (`DEBUG_UNARYMAP != 0 ? $display args : noAction)

interface UnaryMap_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Bool all_outputs_end_token_dequeued();

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
endinterface

module mkUnaryMap#(
    // ALU Interface
`ifdef RTL_FREEZE
    function ActionValue#(Tile) compute_unary(Tile x, Opcode opc),
`else
    function Tile compute_unary(Tile x, Opcode opc),
`endif
    Bit#(4) stage_position
`ifdef RTL_FREEZE
    , Wire#(Bool) alu_requested
`endif
`ifdef PIPELINE_ALUS
    , BF16ReductionPort reduction
`endif
    ) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(Bit#(32)) constant <- mkReg(0);
    
    Vector#(4,TopKTree64) topk_trees <- replicateM(mkTopKTree64);
    PulseWire dequeued <- mkPulseWire;
    Reg#(Bit#(256)) topk_mask <- mkReg(0);
    Reg#(UInt#(9)) topk_remaining <- mkReg(0);
    Reg#(Bool) topk_selecting <- mkReg(False);
    // Polling send/ack must not preempt a start while no result is ready.
    Reg#(Bool) topk_ready[2] <- mkCReg(2, False);
    // Serial-stream TopK state (opc == TOPK_MULTIHOT && constant[31] == 1):
    // 0 = consume input group until st >= phys_rank (or EndToken),
    // 1 = emit k scalar Uint64 index tiles, 2 = emit EndToken.
    Reg#(Bit#(2)) ts_state[2] <- mkCReg(2, 0);
    Reg#(UInt#(16)) ts_idx[2] <- mkCReg(2, 0);
    Reg#(StopToken) ts_group_final_st <- mkReg(1);
    Reg#(Bool) ts_seen_data <- mkReg(False);
    Reg#(Bool) ts_end_after_emit <- mkReg(False);
    Reg#(GlobalPortID) ts_id <- mkReg(unpack(0));
    Reg#(Bit#(64)) ts_cur_val <- mkReg(0);
    Reg#(Bool) ts_val_loaded[2] <- mkCReg(2, False);
`ifndef SYNTHESIS
    Reg#(File) mock_file <- mkReg(InvalidFile);
    Reg#(Bool) topk_trace_emitted <- mkReg(False);
    Reg#(Bit#(256)) mock_mask <- mkReg(0);
    function ActionValue#(Bit#(64)) readMockU64(File f);
        actionvalue
            Bit#(64) val = 0;
            Bool done = False;
            Bool any_digit = False;
            for (Integer i = 0; i < 20; i = i + 1) begin
                if (!done) begin
                    let c <- $fgetc(f);
                    if (c == 10 || c == -1) begin
                        done = True;
                    end else if (c != 13 && c != 32) begin
                        Bool valid = (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
                        if (!valid) $fatal(1, "TopK serial mock: invalid hex digit");
                        Bit#(4) digit = truncate(pack(c >= 97 ? c - 87 : c >= 65 ? c - 55 : c - 48));
                        val = (val << 4) | zeroExtend(digit);
                        any_digit = True;
                    end
                end
            end
            if (!any_digit) $fatal(1, "TopK serial mock: file exhausted before k entries");
            return val;
        endactionvalue
    endfunction
    function ActionValue#(Bit#(256)) readMock(File f, UInt#(9) width, UInt#(9) k);
        actionvalue
            Bit#(256) mask=0;
            for (Integer i=0; i<64; i=i+1) begin
                let c <- $fgetc(f);
                Bool valid=(c>=48 && c<=57)||(c>=65 && c<=70)||(c>=97 && c<=102);
                if (!valid) $fatal(1,"TopK mock: expected 64 hex digits, file exhausted or malformed");
                Bit#(4) digit=truncate(pack(c>=97 ? c-87 : c>=65 ? c-55 : c-48));
                mask=(mask<<4)|zeroExtend(digit);
            end
            let nl <- $fgetc(f);
            if (nl != 10) $fatal(1,"TopK mock: expected newline after 64 digits");
            UInt#(9) count=0;
            for (Integer i=0;i<256;i=i+1) begin
                if (mask[i]==1) begin
                    count=count+1;
                    if (fromInteger(i)>=width) $fatal(1,"TopK mock bit outside width");
                end
            end
            if(count!=k) $fatal(1,"TopK mock cardinality differs from k");
            return mask;
        endactionvalue
    endfunction
`endif

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

`ifdef PIPELINE_ALUS
    Bool reducing = opc == ROWWISE_SUM_BF16 || opc == COLWISE_SUM_BF16;
    rule request_reduction (!reconfiguring && configured == CONFIGURED && reducing);
        Bool dataOrEnd = False;
        if (input_message.body matches tagged Tag_Data {tagged Tag_Tile .t,.st,.lt}) dataOrEnd = True;
        if (input_message.body matches tagged Tag_EndToken) dataOrEnd = True;
        reduction.request(dataOrEnd);
    endrule
    rule feed_reduction (!reconfiguring && configured == CONFIGURED && reducing);
        if (input_message.body matches tagged Tag_Data {tagged Tag_Tile .tile,.st,.lt}) begin
            reduction.enq(tile, opc == COLWISE_SUM_BF16,
                MatmulToken {id:input_message.id, st:st, t_st:lt, end_token:False});
            dequeued.send;
        end else if (input_message.body matches tagged Tag_EndToken) begin
            reduction.enq(0, False, MatmulToken {id:input_message.id, st:0, t_st:0, end_token:True});
            dequeued.send;
        end
    endrule
    rule show_reduction (!reconfiguring && configured == CONFIGURED && reducing);
        output_message <= fmap(unpack, reduction.result);
    endrule
`endif
`ifdef RTL_FREEZE
    rule request_arithmetic (!reconfiguring && configured == CONFIGURED && opc != TOPK_MULTIHOT
`ifdef PIPELINE_ALUS
        && !reducing
`endif
        && opc != MUL_CONST_U64 && opc != TO_CONST_U64);
        if (input_message.body matches tagged Tag_Data {.d,.st,.lt} &&& d matches tagged Tag_Tile .t)
            alu_requested <= True;
    endrule
`endif

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& opc != TOPK_MULTIHOT
`ifdef PIPELINE_ALUS
        &&& !reducing
`endif
        );
        if (input_message.body matches tagged Tag_Data .inner_tuple) begin
            let data = tpl_1(inner_tuple);
            let st = tpl_2(inner_tuple);
            let t_st = tpl_3(inner_tuple);
            if (data matches tagged Tag_Tile .in_tile) begin
`ifdef RTL_FREEZE
                Tile out = ?;
                if (opc == MUL_CONST_U64 || opc == TO_CONST_U64)
                    out = compute_u64_unary(in_tile, opc, truncate(constant));
                else begin
                    let computed <- compute_unary(in_tile, opc);
                    out = computed;
                end
`else
                let out = (opc == MUL_CONST_U64 || opc == TO_CONST_U64)
                    ? compute_u64_unary(in_tile, opc, truncate(constant))
                    : compute_unary(in_tile, opc);
`endif
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile out, st, t_st),
                    id: input_message.id
                };
            end
        end else if (input_message.body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_message.id
            };
        end
    endrule


    Bool topk_mh = (opc == TOPK_MULTIHOT && constant[31] == 0);
    Bool topk_serial = (opc == TOPK_MULTIHOT && constant[31] == 1);

    // The upstream commit interface holds the dense score tile stable until
    // our output is acknowledged. Only the selected mask and counter are stored.
    rule topk_start (!reconfiguring && configured == CONFIGURED && topk_mh
                    && !topk_selecting && !topk_ready[0]
                    &&& input_message.body matches tagged Tag_Data {.payload, .st, .t_st}
                    &&& payload matches tagged Tag_Tile .in_tile);
        UInt#(9) width=unpack(constant[17:9]);
        UInt#(9) k=unpack(constant[8:0]);
        Bool check_scores=True;
`ifndef SYNTHESIS
        // Compact timing payloads are not BF16 scores. File-overridden TopK
        // still executes all k selection cycles, but only its file mask is used.
        if(constant[27]==1 && valueOf(SizeOf#(Tile))<4096) check_scores=False;
`endif
        for(Integer i=0;i<256;i=i+1) begin
            Bit#(16) score=truncate(in_tile>>(16*i));
            if(check_scores && fromInteger(i)<width) dynamicAssert(!topk_bf16_nan(score),"TOPK NaN score");
        end
`ifndef SYNTHESIS
        topk_trace_emitted <= False;
        let ticks <- $time;
        $display("[TOPK_TRACE CC:%0d event:start k:%0d width:%0d override:%0d]", ticks/10,k,width,constant[27]);
`endif
        topk_mask<=0;
        topk_remaining<=k;
        topk_selecting<=k!=0;
        topk_ready[0]<=k==0;
`ifndef SYNTHESIS
        if (constant[27]==1) begin
            let m <- readMock(mock_file,width,k);
            mock_mask<=m;
        end
`endif
    endrule

    rule topk_end (!reconfiguring && configured == CONFIGURED && topk_mh
                  && !topk_selecting && !topk_ready[0]
                  &&& input_message.body matches tagged Tag_EndToken);
        output_message<=tagged Valid input_message;
    endrule

    rule topk_select (!reconfiguring && configured == CONFIGURED && topk_mh
                     && topk_selecting
                     &&& input_message.body matches tagged Tag_Data {.payload, .st, .t_st}
                     &&& payload matches tagged Tag_Tile .in_tile);
        Vector#(4,TopKCandidate) winners=newVector;
        UInt#(9) width=unpack(constant[17:9]);
        for(Integer bank=0;bank<4;bank=bank+1) begin
            Vector#(64,TopKCandidate) candidates=newVector;
            for(Integer lane=0;lane<64;lane=lane+1) begin
                Integer i=bank*64+lane;
                candidates[lane]=TopKCandidate {valid:fromInteger(i)<width && topk_mask[i]==0,
                    score:truncate(in_tile>>(16*i)),index:fromInteger(i)};
            end
            winners[bank]=topk_trees[bank].maximum(candidates);
        end
        let winner=topk_choose(topk_choose(winners[0],winners[1]),topk_choose(winners[2],winners[3]));
        topk_mask<=winner.valid ? topk_mask | (256'b1<<winner.index) : topk_mask;
        topk_remaining<=topk_remaining-1;
        if(topk_remaining==1) begin
            topk_selecting<=False;
            topk_ready[0]<=True;
        end
    endrule

    rule topk_output (!reconfiguring && configured == CONFIGURED && topk_mh
                     && topk_ready[0]
                     &&& input_message.body matches tagged Tag_Data {.payload, .st, .t_st});
        Bit#(256) mask=topk_mask;
`ifndef SYNTHESIS
        if(constant[27]==1) mask=mock_mask;
        if (!topk_trace_emitted) begin
            let ticks <- $time;
            $display("[TOPK_TRACE CC:%0d event:result mask:%h]",ticks/10,mask);
            topk_trace_emitted <= True;
        end
`endif
        output_message<=tagged Valid ChannelMessage {
            body:tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(mask),st,t_st),id:input_message.id};
    endrule

    // Serial-stream TopK (constant[31] == 1): reduce each group up to st >= phys_rank
    // (or EndToken when phys_rank == 0), then emit k scalar Uint64 index tiles.
    rule topk_stream_consume (!reconfiguring && configured == CONFIGURED && topk_serial
                              && ts_state[0] == 0
                              &&& input_message.body matches tagged Tag_Data {.payload, .st, .t_st});
        UInt#(16) k = unpack(constant[15:0]);
        StopToken min_st = zeroExtend(unpack(constant[17:16]));
        StopToken phys_rank = zeroExtend(unpack(constant[30:28]));
        ts_id <= input_message.id;
        if (phys_rank != 0 && st >= phys_rank) begin
            StopToken reduced_st = st - phys_rank + 1;
            ts_group_final_st <= max(reduced_st, max(min_st, 1));
            ts_idx[0] <= 0;
            ts_val_loaded[0] <= False;
            ts_seen_data <= False;
            ts_end_after_emit <= False;
            ts_state[0] <= (k == 0) ? 0 : 1;
        end else begin
            ts_seen_data <= True;
        end
        dequeued.send();
    endrule

    rule topk_stream_on_end (!reconfiguring && configured == CONFIGURED && topk_serial
                             && ts_state[0] == 0
                             &&& input_message.body matches tagged Tag_EndToken);
        UInt#(16) k = unpack(constant[15:0]);
        StopToken min_st = zeroExtend(unpack(constant[17:16]));
        ts_id <= input_message.id;
        if (ts_seen_data && k != 0) begin
            ts_group_final_st <= max(min_st, 1);
            ts_idx[0] <= 0;
            ts_val_loaded[0] <= False;
            ts_seen_data <= False;
            ts_end_after_emit <= True;
            ts_state[0] <= 1;
        end else begin
            ts_state[0] <= 2;
        end
        dequeued.send();
    endrule

    rule topk_stream_load (!reconfiguring && configured == CONFIGURED && topk_serial
                           && ts_state[0] == 1 && !ts_val_loaded[0]);
        Bit#(64) val = zeroExtend(pack(ts_idx[0]));
`ifndef SYNTHESIS
        if (constant[27] == 1) begin
            val <- readMockU64(mock_file);
        end
`endif
        ts_cur_val <= val;
        ts_val_loaded[0] <= True;
    endrule

    rule topk_stream_emit (!reconfiguring && configured == CONFIGURED && topk_serial
                           && ts_state[0] == 1 && ts_val_loaded[0]);
        UInt#(16) k = unpack(constant[15:0]);
        Bool is_last = (ts_idx[0] + 1 == k);
        StopToken out_st = is_last ? ts_group_final_st : 0;
        TileSt out_t_st = is_last ? 1 : 0;
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(ts_cur_val), out_st, out_t_st),
            id: ts_id
        };
    endrule

    rule topk_stream_emit_end (!reconfiguring && configured == CONFIGURED && topk_serial
                               && ts_state[0] == 2);
        output_message <= tagged Valid ChannelMessage {
            body: tagged Tag_EndToken,
            id: ts_id
        };
    endrule

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
`ifdef PIPELINE_ALUS
        reduction.clear;
`endif
`ifndef SYNTHESIS
        if(mock_file!=InvalidFile) $fclose(mock_file);
        File next_mock_file=InvalidFile;
`endif
        topk_mask <= 0;
        topk_remaining <= 0;
        topk_selecting <= False;
        topk_ready[0] <= False;
        ts_state[0] <= 0;
        ts_idx[0] <= 0;
        ts_group_final_st <= 1;
        ts_seen_data <= False;
        ts_end_after_emit <= False;
        ts_val_loaded[0] <= False;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            if (x.opc == TOPK_MULTIHOT) begin
                if (x.constant[31] == 1) begin
                    UInt#(16) k_s = unpack(x.constant[15:0]);
                    dynamicAssert(k_s > 0, "Invalid TOPK serial_stream k");
                end else begin
                    UInt#(9) width = unpack(x.constant[17:9]);
                    UInt#(9) k = unpack(x.constant[8:0]);
                    dynamicAssert(width > 0 && width <= 256 && k <= width, "Invalid TOPK_MULTIHOT configuration");
                    Bool scores_available = valueOf(SizeOf#(Tile)) >= 4096;
`ifndef SYNTHESIS
                    // Only an explicit simulation override permits compact payloads.
                    if (x.constant[27] == 1) scores_available = True;
`endif
                    dynamicAssert(scores_available, "Real dense TopK requires SIM_SCALAR_BITS=16");
                end
            end
`ifndef SYNTHESIS
            if (x.opc == TOPK_MULTIHOT && x.constant[27] == 1) begin
                let f <- $fopen(pathForId(unpack(x.constant[26:18])), "r");
                if (f == InvalidFile) $fatal(1, "Cannot open TopK mock file");
                next_mock_file = f;
            end
`endif
            opc <= x.opc;
            constant <= x.constant;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin 
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
`ifndef SYNTHESIS
        mock_file<=next_mock_file;
`endif
    endmethod
    
    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return dequeued;
        endmethod
    endinterface
    
    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
`ifndef SYNTHESIS
                if(topk_mh && constant[27]==1) begin
                    let c <- $fgetc(mock_file);
                    if(c != -1) $fatal(1,"Unused TopK mock masks");
                end
`endif
            end
            if (topk_serial) begin
                UInt#(16) k = unpack(constant[15:0]);
                if (ts_state[1] == 1) begin
                    ts_val_loaded[1] <= False;
                    if (ts_idx[1] + 1 == k) begin
                        ts_state[1] <= ts_end_after_emit ? 2 : 0;
                    end else begin
                        ts_idx[1] <= ts_idx[1] + 1;
                    end
                end else if (ts_state[1] == 2) begin
                    ts_state[1] <= 0;
                end
            end else begin
                if (topk_mh && topk_ready[1]) begin
                    topk_ready[1] <= False;
                end
`ifdef PIPELINE_ALUS
                if (reducing) reduction.deq;
                else dequeued.send();
`else
                dequeued.send();
`endif
            end
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule

// Simple compute_unary function for testing
function Tile test_compute_unary(Tile x, Opcode opc);
    case (opc) matches
        NEGATE_BF16: return negate_tile(x);
        ID: return x;
        default: return x;
    endcase
endfunction
