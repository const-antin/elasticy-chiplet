import Vector::*;
import StmtFSM::*;
import FIFO::*;

interface Selector;
    method Action enq(int v);
    method Action set_val(int v);
    method ActionValue#(int) get;
endinterface

module mkSelectorTest (Selector);
    FIFO#(int) f1 <- mkFIFO();
    FIFO#(int) f2 <- mkFIFO();
    Reg#(int) selector <- mkReg(0);

    let fs = cons(f1, cons(f2, nil));

    method Action enq(int v);
        f2.enq(v);
    endmethod 

    method Action set_val(int v);
        selector <= v;
    endmethod 

    method ActionValue#(int) get;
        let x;
        if (selector == 0) begin 
            x = fs[0].first;
            fs[0].deq;
        end else begin 
            x = fs[1].first;
            fs[1].deq;
        end 
        return x;
    endmethod 
endmodule

module mkTest (Empty);
    let selector <- mkSelectorTest;

    mkAutoFSM(
        seq 
            selector.set_val(1);
            selector.enq(1);
            action 
                let x <- selector.get();
                $display("Got: %d", x);
            endaction 

        endseq 
    );
endmodule