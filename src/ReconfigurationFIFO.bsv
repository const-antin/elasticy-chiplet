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

    method ActionValue#(Maybe#(t)) get_reconfigure();
endinterface

module mkReconfigurationFIFO(ReconfigurationFIFO#(t)) provisos (Bits#(t, a__));
    FIFOF#(t) f <- mkGLFIFOF(False, True); // Its important that this is a 1-state FIFO

    interface GetS getS; 
        method Action deq() if (f.notEmpty);
            f.deq;
        endmethod 

        method t first() if (f.notEmpty);
            return f.first;
        endmethod 
    endinterface

    interface Put put;
        method Action put(t m);
            f.enq(m);
        endmethod 
    endinterface 

    method ActionValue#(Maybe#(t)) get_reconfigure();
        f.clear();
        Maybe#(t) r;
        if (f.notEmpty) begin 
            r = tagged Valid f.first;
        end else begin 
            r = tagged Invalid;
        end 
        return r;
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