package PipelinedMatmulMap;
import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import BinaryMap::*;
import PipelinedBF16::*;

// The matmul version commits inputs when the pipeline accepts them, and
// commits completion only after the ordered End leaves its final stage.
module mkPipelinedMatmulMap(BinaryMap_IFC);
    let pipe <- mkBF16MatmulPipeline;
    Vector#(2, Wire#(ChannelMessage)) inputs <- replicateM(mkWire);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) transposeB <- mkReg(False);
    Reg#(Bool) tokensFromSecond <- mkReg(False);
    Reg#(Bool) skipStopCheck <- mkReg(False);
    Reg#(Bool) ended <- mkReg(True);
    PulseWire reconfiguring <- mkPulseWire;
    PulseWire accepted <- mkPulseWire;
    PulseWire acked <- mkPulseWire;

    rule feed(!reconfiguring && configured);
        if (inputs[0].body matches tagged Tag_Data {tagged Tag_Tile .a, .sa, .ta} &&&
            inputs[1].body matches tagged Tag_Data {tagged Tag_Tile .b, .sb, .tb}) begin
            if (!tokensFromSecond && !skipStopCheck && sa != sb) begin
                $display("ERROR: BinaryMap received inputs with different stop tokens");
                $fatal(1);
            end
            pipe.enq(a, b, transposeB, MatmulToken {id:inputs[0].id,
                st:tokensFromSecond ? sb : sa, t_st:tokensFromSecond ? max(ta,tb) : ta, end_token:False});
            accepted.send;
        end else if (inputs[0].body matches tagged Tag_EndToken &&& inputs[1].body matches tagged Tag_EndToken) begin
            pipe.enq(0, 0, False, MatmulToken {id:inputs[0].id, st:0, t_st:0, end_token:True});
            accepted.send;
        end
    endrule
    rule retire(!reconfiguring && acked);
        ChannelMessage m = unpack(pipe.first);
        pipe.deq;
        if (m.body matches tagged Tag_EndToken) ended <= True;
    endrule
    function Action configure(Maybe#(BinaryMapConfig) cfg);
        action
            reconfiguring.send;
            pipe.clear;
            configured <= isValid(cfg);
            ended <= !isValid(cfg);
            if (cfg matches tagged Valid .c) begin
                transposeB <= c.opc == MATMUL_T_BF16;
                tokensFromSecond <= c.tokens_from_input_1;
                skipStopCheck <= c.skip_stop_token_check;
            end
        endaction
    endfunction
    function RecvCommit#(ChannelMessageBits) recvPort(Integer i);
        return interface RecvCommit;
            method Action datain(ChannelMessageBits bits); inputs[i] <= unpack(bits); endmethod
            method Bool accept = accepted;
        endinterface;
    endfunction
    interface recv = genWith(recvPort);
    interface SendCommit send;
        method Maybe#(ChannelMessageBits) dataout;
            return !reconfiguring && pipe.notEmpty ? tagged Valid pipe.first : tagged Invalid;
        endmethod
        method Action ack; acked.send; endmethod
    endinterface
    method Action set_new_config_raw(Maybe#(BinaryMapConfig) cfg); configure(cfg); endmethod
    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) cfg);
        Maybe#(BinaryMapConfig) raw = tagged Invalid;
        if (cfg matches tagged Valid (tagged Tag_BinaryMap .c)) raw = tagged Valid c;
        configure(raw);
    endmethod
    method Bool all_outputs_end_token_dequeued = ended;
endmodule
endpackage
