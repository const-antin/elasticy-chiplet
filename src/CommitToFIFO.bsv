import CommitIfc::*;
import Types::*;
import FIFOF::*;

interface RecvCommitToFIFOF#(type t);
    interface FIFOF#(t) fifof;
    interface RecvCommit#(t) recv;
endinterface 

module mkRecvCommitToFIFOF (RecvCommitToFIFOF#(t)) provisos (Bits#(t, a__));
    Wire#(Maybe#(t)) data <- mkDWire(tagged Invalid);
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
            accepted <= True;
        endmethod

        method t first() if (data matches tagged Valid .v);
            return v;
        endmethod

        method Bool notEmpty();
            return isValid(data);
        endmethod 
    endinterface
endmodule

interface FIFOFToSendCommit#(type t);
    interface SendCommit#(t) send;
    interface FIFOF#(t) fifof;
endinterface 

module mkFIFOFToSendCommit (FIFOFToSendCommit#(t)) provisos (Bits#(t, a__));
    Wire#(Maybe#(t)) data <- mkDWire(tagged Invalid);
    Wire#(Bool) acknowledged <- mkDWire(False);

    interface SendCommit send;
        method t dataout() if (data matches tagged Valid .v);
            return v;
        endmethod

        method Action ack();
            acknowledged <= True;
        endmethod
    endinterface

    interface FIFOF fifof;
        method Action deq() if (isValid(data));
            acknowledged <= True;
        endmethod 

        method Bool notEmpty();
            return isValid(data);
        endmethod 

        method t first() if (data matches tagged Valid .v);
            return v;
        endmethod 
    endinterface
endmodule

(* synthesize *)
module mkFIFOFToSendCommitChannelMessage(FIFOFToSendCommit#(ChannelMessage));
    FIFOFToSendCommit#(ChannelMessage) _temp <- mkFIFOFToSendCommit;
    return _temp;
endmodule

(* synthesize *)
module mkFIFOFToRecvCommitChannelMessage(RecvCommitToFIFOF#(ChannelMessage));
    RecvCommitToFIFOF#(ChannelMessage) _temp <- mkRecvCommitToFIFOF;
    return _temp;
endmodule