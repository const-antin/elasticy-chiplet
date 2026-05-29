import CommitIfc::*;
import Types::*;
import FIFOF::*;
import SpecialFIFOs::*;
import InterconnectTypes::*;
import Parameters::*;
import Types::*;
import HandshakeTypes::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_COMMITTOFIFO
    `define DEBUG_COMMITTOFIFO_DISPLAY(args) $display args
`else
    `define DEBUG_COMMITTOFIFO_DISPLAY(args) if (False) $display args
`endif

// Bridge a FIFO of ChannelMessage to SendCommit(DataWithPTarget).
// This is used to expose commit-style neighbor_out while feeding mkMemoryUnit with a ChannelMessage FIFOF.
interface SendCommitToFIFOF#(type t);
    interface SendCommit#(t) send;
    interface SendCommit#(Maybe#(t)) send_maybe;
    interface FIFOF#(ChannelMessageBits) fifof;
endinterface

// Helper to convert ChannelMessage → DataWithPTarget.
function DataWithPTarget ch_to_ptarget(ChannelMessage m);
    XLoc tx = 0; YLoc ty = 0;
    case (m.body) matches
        // tagged Tag_NoC .p: begin
        //     // Resize Coords (NUM_PMUS) → Location (IC_MAX_*).
        //     tx = unpack(resize(pack(p.target.x)));
        //     ty = unpack(resize(pack(p.target.y)));
        // end
        tagged Tag_Terminate .rc: begin
            tx = rc.location.x; ty = rc.location.y;
        end
        default: begin
            // Default to local (0,0) if no target embedded
            tx = 0; ty = 0;
        end
    endcase
    return DataWithPTarget { data: pack(m), x: tx, y: ty };
endfunction

(* synthesize *)
module mkFIFOFToSendCommitDataWithPTarget(SendCommitToFIFOF#(DataWithPTarget));
    // Stateless handshake bridge over ChannelMessage FIFO; outputs DataWithPTarget
    FIFOF#(ChannelMessageBits) inner_fifo <- mkPipelineFIFOF;
    PulseWire deq_pulse <- mkPulseWireOR;

    rule deq if (deq_pulse);
        inner_fifo.deq();
    endrule

    interface SendCommit send;
        method DataWithPTarget dataout() if (inner_fifo.notEmpty());
            return ch_to_ptarget(unpack(inner_fifo.first()));
        endmethod

        method Action ack();
            if (inner_fifo.notEmpty()) begin
                deq_pulse.send();
            end
        endmethod
    endinterface

    interface SendCommit send_maybe;
        method Maybe#(DataWithPTarget) dataout();
            Maybe#(DataWithPTarget) r = tagged Invalid;
            if (inner_fifo.notEmpty()) begin
                r = tagged Valid ch_to_ptarget(unpack(inner_fifo.first()));
            end
            return r;
        endmethod
        method Action ack();
            if (inner_fifo.notEmpty()) begin
                deq_pulse.send();
            end
        endmethod
    endinterface

    interface FIFOF fifof = inner_fifo;
endmodule
