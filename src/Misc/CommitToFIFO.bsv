import CommitIfc::*;
import Types::*;
import FIFOF::*;
import SpecialFIFOs::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_COMMITTOFIFO
    `define DEBUG_COMMITTOFIFO_DISPLAY(args) $display args
`else
    `define DEBUG_COMMITTOFIFO_DISPLAY(args) if (False) $display args
`endif

interface RecvCommitToFIFOF#(type t);
    interface FIFOF#(t) fifof;
    interface RecvCommit#(t) recv;
endinterface 

module mkRecvCommitToFIFOF (RecvCommitToFIFOF#(t)) provisos (Bits#(t, a__));
    Wire#(Maybe#(t)) data <- mkUnsafeDWire(tagged Invalid);
    Wire#(Bool) accepted <- mkDWire(False);

    interface RecvCommit recv;
        method Action datain(t d);
            data <= tagged Valid d;
        endmethod

        method Bool accept();
            return accepted;
        endmethod
    endinterface

    interface FIFOF fifof;
        method Action deq();
            if (isValid(data)) begin
                accepted <= True;
            end
        endmethod

        method t first() if (isValid(data));
            return data.Valid;
        endmethod

        method Bool notEmpty();
            return isValid(data);
        endmethod 
    endinterface
endmodule

interface FIFOFToSendCommit#(type t);
    interface SendCommit#(t) send;
    interface SendCommit#(Maybe#(t)) send_maybe;
    interface FIFOF#(t) fifof;
endinterface 

module mkFIFOFToSendCommit (FIFOFToSendCommit#(t)) provisos (Bits#(t, a__));
    // Stateless handshake bridge: one-cycle handoff; producer can enqueue when empty or acked
    FIFOF#(t) inner_fifo <- mkPipelineFIFOF;
    PulseWire deq_pulse <- mkPulseWireOR;

    rule deq if (deq_pulse);
        inner_fifo.deq();
    endrule

    interface SendCommit send;
        method t dataout();
            return inner_fifo.first();
        endmethod

        method Action ack();
            if (inner_fifo.notEmpty()) begin
                deq_pulse.send();
            end 
        endmethod
    endinterface

    interface SendCommit send_maybe;
        method Action ack();
            if (inner_fifo.notEmpty()) begin
                deq_pulse.send();
            end
        endmethod
        method Maybe#(t) dataout();
            Maybe#(t) result = tagged Invalid;
            if (inner_fifo.notEmpty()) begin
                result = tagged Valid inner_fifo.first();
            end
            return result;
        endmethod
    endinterface

    interface FIFOF fifof = inner_fifo;
endmodule

(* synthesize *)
module mkFIFOFToSendCommitChannelMessageBits(FIFOFToSendCommit#(ChannelMessageBits));
    FIFOFToSendCommit#(ChannelMessageBits) _temp <- mkFIFOFToSendCommit;
    return _temp;
endmodule

(* synthesize *)
module mkFIFOFToRecvCommitChannelMessageBits(RecvCommitToFIFOF#(ChannelMessageBits));
    RecvCommitToFIFOF#(ChannelMessageBits) _temp <- mkRecvCommitToFIFOF;
    return _temp;
endmodule

module mkTestNotFullPropagation(Empty);
    FIFOFToSendCommit#(ChannelMessage) send <- mkFIFOFToSendCommit;

    Reg#(Bool) not_full <- mkReg(True);

    rule attach_not_full; 
        if (not_full) begin
            send.send.ack();
        end else begin
            // nothing ;
        end
        not_full <= !not_full;
    endrule 

    rule print_not_full;
        `DEBUG_COMMITTOFIFO_DISPLAY(("Not full: %d", send.fifof.notFull()));
    endrule 
endmodule