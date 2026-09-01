
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Connectable::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_BINARYMAP 0
`define DEBUG_BINARYMAP_DISPLAY(args) (`DEBUG_BINARYMAP != 0 ? $display args : noAction)

interface BinaryMap_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_new_config_raw(Maybe#(BinaryMapConfig) new_config);

    method Bool all_outputs_end_token_dequeued();
endinterface

module mkBinaryMap#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (BinaryMap_IFC);

    Vector#(2, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Bool) tokens_from_input_1 <- mkReg(False);
    Reg#(Bool) skip_stop_token_check <- mkReg(False);
    PulseWire output_enqueued <- mkPulseWire;

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_messages[0].body matches tagged Tag_Data .inner_tuple1 &&& input_messages[1].body matches tagged Tag_Data .inner_tuple2) begin
            let data1 = tpl_1(inner_tuple1);
            let st1 = tpl_2(inner_tuple1);
            let t_st1 = tpl_3(inner_tuple1);
            let data2 = tpl_1(inner_tuple2);
            let st2 = tpl_2(inner_tuple2);
            let t_st2 = tpl_3(inner_tuple2);

            if (!tokens_from_input_1 && !skip_stop_token_check) begin
                if (st1 != st2) begin
                    $display("ERROR: BinaryMap received inputs with different stop tokens");
                    $display("Input 1: ", fshow(input_messages[0]));
                    $display("Input 2: ", fshow(input_messages[1]));
                    $fatal(-1);
                end
            end

            if (data1 matches tagged Tag_Tile .tile1 &&& data2 matches tagged Tag_Tile .tile2) begin
                let out = compute_binary(tile1, tile2, opc);
                let out_st = tokens_from_input_1 ? st2 : st1;
                // `st` comes from the designated operand. `t_st` takes the
                // MAX of both ONLY when input 1 is designated: a Scan fold
                // designates input 1 because the loop-carried state's
                // PHYSICAL tokens are meaningless -- but its LOGICAL token
                // carries the level the loop itself added (see Select.bsv),
                // and that level has to survive to reach TakeLast. Max keeps
                // the streamed operand's own logical levels and adds the
                // loop's on top.
                //
                // skip_stop_token_check alone does NOT take the max: that
                // mode is "pair a foreign-structured side stream into this
                // one" (the ragged-mask apply zips), and the side stream's
                // own group closures must NOT leak into the output. Measured
                // failure when it did: the mask stream's cache-walk request
                // close (st=4, t_st=2) arrived mid-invocation and max()
                // stamped t_st=2 onto scores whose own stream never exceeds
                // t_st=1 there; scan_m treated it as a level-2 logical close
                // and the scan ring wedged at ~4 of 256 invocations --
                // uniformly, in every mask variant, while mask-off completed.
                let t_st_max = (t_st1 > t_st2) ? t_st1 : t_st2;
                let out_t_st = tokens_from_input_1 ? t_st_max : t_st1;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile out, out_st, out_t_st),
                    id: input_messages[0].id
                };
            end
        end else if (input_messages[0].body matches tagged Tag_EndToken &&& input_messages[1].body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_messages[0].id
            };
        end
    endrule

    function generate_recv_commit(chan_idx);
        return (interface RecvCommit#(ChannelMessageBits)
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[chan_idx] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return output_enqueued;
            endmethod
        endinterface);
    endfunction

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_BinaryMap .x) begin
            input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
            tokens_from_input_1 <= x.tokens_from_input_1;
            skip_stop_token_check <= x.skip_stop_token_check;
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
            tokens_from_input_1 <= x.tokens_from_input_1;
            skip_stop_token_check <= x.skip_stop_token_check;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end 
    endmethod 
    

    interface SendCommit send; 
        method Action ack();
            let _unused = `DEBUG_BINARYMAP_DISPLAY(("BinaryMap: ack"));
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            output_enqueued.send();
        endmethod 

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod 
    endinterface 

    interface recv = genWith(generate_recv_commit);

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule

// Helper function for testing - wraps add_tile to match compute_binary signature
function Tile add_bf16(Tile x, Tile y, Opcode opc);
    return add_tile(x, y);
endfunction
