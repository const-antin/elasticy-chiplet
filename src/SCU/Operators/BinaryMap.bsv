
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Connectable::*;
import Configs::*;
import FShow::*;
import ALU::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_BINARYMAP
`define DEBUG_BINARYMAP_DISPLAY(args) $display args
`else
`define DEBUG_BINARYMAP_DISPLAY(args) if (False) $display args
`endif

interface BinaryMap_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    interface SendCommit#(BinaryALURequest) to_alu;
    interface RecvCommit#(ChannelMessageBodyBits) from_alu;

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_new_config_raw(Maybe#(BinaryMapConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

module mkBinaryMap#(Bit#(4) stage_position) (BinaryMap_IFC);

    Vector#(2, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    PulseWire inputs_consumed <- mkPulseWire;

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // ALU request/response FIFOs (parent wires these to SharedMatmulALU.binary)
    FIFOF#(BinaryALURequest) alu_req_fifo <- mkFIFOF;
    FIFOF#(Tile) alu_res_fifo <- mkFIFOF;

    // Stash one input message per in-flight request so we can reconstruct the output
    FIFOF#(ChannelMessage) meta_fifo <- mkFIFOF;

    rule push_request if (!reconfiguring && configured == CONFIGURED);
        if (input_messages[0].body matches tagged Tag_Inner .it1
            &&& input_messages[1].body matches tagged Tag_Inner .it2) begin
            let {d1, st1, cnt1, et1} = it1;
            let {d2, st2, cnt2, et2} = it2;

            if (st1 != st2 || et1 != et2) begin
                `DEBUG_BINARYMAP_DISPLAY(("ERROR: BinaryMap received inputs with mismatched stop/end tokens"));
                $fatal(-1);
            end

            if (d1 matches tagged Tag_Tile .tile1
                &&& d2 matches tagged Tag_Tile .tile2) begin
                alu_req_fifo.enq(tuple3(tile1, tile2, opc));
                meta_fifo.enq(input_messages[0]);
                inputs_consumed.send();
            end
        end
    endrule

    rule pull_result;
        let result = alu_res_fifo.first;
        alu_res_fifo.deq;
        let orig = meta_fifo.first;
        meta_fifo.deq;
        if (orig.body matches tagged Tag_Inner .inner_tuple) begin
            let {_d, st, cnt, et} = inner_tuple;
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile result, st, cnt + 1, et),
                id: orig.id,
                ctr: 0
            };
        end
    endrule

    // CommitIfc wrappers — parent connects these to ALU ports via mkConnection
    SendCommit#(BinaryALURequest) to_alu_ifc <- mkSendCommit(alu_req_fifo);
    RecvCommit#(Tile) from_alu_ifc <- mkRecvCommit(alu_res_fifo);

    function generate_recv_commit(chan_idx);
        return (interface RecvCommit#(ChannelMessageBits)
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[chan_idx] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return inputs_consumed;
            endmethod
        endinterface);
    endfunction

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_BinaryMap .x) begin
            opc <= x.opc;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    method Action set_new_config_raw(Maybe#(BinaryMapConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .x) begin
            opc <= x.opc;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message))
                rg_outputs_end_token_acked[1] <= True;
        endmethod
        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    interface recv     = genWith(generate_recv_commit);
    interface to_alu   = to_alu_ifc;
    interface from_alu = from_alu_ifc;

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
