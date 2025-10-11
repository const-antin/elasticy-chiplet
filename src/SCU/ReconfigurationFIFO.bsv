import Types::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import GetPut::*;

// My special required fifo
// 1. Store exactly one element 
// 2. if reconfigure(), don't store anything 
// 3. if reconfigure(), get the current thing inside and move it outside 
// 4. if reconfigure(), the deq() has to happen from the reconfigure not the other thing 

interface ReconfigurationFIFO#(type t);
    interface GetS#(t) getS;
    interface Put#(t) put;

    method ActionValue#(Maybe#(t)) get_reconfigure(Maybe#(t) a);
endinterface

module mkReconfigurationFIFO(ReconfigurationFIFO#(t)) provisos (Bits#(t, a__), FShow#(t));
    PulseWire written <- mkPulseWire;
    Reg#(Maybe#(t)) r[3] <- mkCReg(3, tagged Invalid);

    interface GetS getS; 
        method Action deq() if (r[1] matches tagged Valid .v &&& !written);
            r[1] <= tagged Invalid; 
        endmethod 

        method t first() if (r[1] matches tagged Valid .v &&& !written);
            return v;
        endmethod 
    endinterface

    interface Put put;
        method Action put(t m) if (r[2] matches tagged Invalid &&& !written);
            r[2] <= tagged Valid m;
        endmethod 
    endinterface 

    method ActionValue#(Maybe#(t)) get_reconfigure(Maybe#(t) a);
        written.send();
        r[0] <= a;
        return r[0];
    endmethod
endmodule

module mkEmpty (Empty);
    let fifo <- mkReconfigurationFIFO();

    ChannelMessage t = unpack(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule cc_; 
        cc <= cc + 1;
    endrule 

    rule enq;
        fifo.put.put(t);
        $display("Send at %d", cc);
    endrule 

    // rule do_reconf; 
    //     let x <- fifo.get_reconfigure();    
    //     $display("Reconfigure");
    // endrule 
// 
    rule do_deq;
        fifo.getS.deq();
        $display("Deq at %d", cc);
    endrule 
endmodule 