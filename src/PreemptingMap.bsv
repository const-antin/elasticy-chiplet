import InputAdapter::*;
import PreemptionTable2::*;
import StmtFSM::*;
import Vector::*;
import GetPut::*;
import FIFO::*;

interface Map_IFC;
    method Action configure(StreamID sid);
endinterface 

module mkMap#(
    InputAdapter_IFC in_a,
    InputAdapter_IFC in_b, 
    Put#(ChannelMessage) out
) (Map_IFC);

    rule compute;
        let ia <- in_a.get.get();
        let ib <- in_b.get.get();
        out.put(ia);
    endrule 

    method Action configure(StreamID sid);
        $display("Reconfiguring map to %d", sid);
        in_a.configure(sid);
        in_b.configure(sid);
    endmethod 
endmodule

module mkTest (Empty);
    let in_a <- mkFIFO();
    let in_b <- mkFIFO();
    let out_a <- mkFIFO();

    let preempt_request_a <- mkFIFO();
    let preempt_request_b <- mkFIFO();
    let in_preempt_a <- mkFIFO();
    let in_preempt_b <- mkFIFO();
    let out_preempt_a <- mkFIFO();
    let out_preempt_b <- mkFIFO();

    let preempt_a <- mkInputAdapter(
        in_a, toPut(preempt_request_a), fifoToGetS(out_preempt_a), toPut(in_preempt_a), 0, "adapt_a"
    );
    let preempt_b <- mkInputAdapter(
        in_b, toPut(preempt_request_b), fifoToGetS(out_preempt_b), toPut(in_preempt_b), 1, "adapt_b"
    );

    let map <- mkMap(preempt_a, preempt_b, toPut(out_a));

    PreemptionTable_IFC#(5, 5, NUM_PORTS) preemptionTable <- mkPreemptionTable(
        cons(toGet(in_preempt_a), (cons(toGet(in_preempt_b), nil))), 
        cons(toPut(out_preempt_a), (cons(toPut(out_preempt_b), nil))),
        cons(toGet(preempt_request_a), (cons(toGet(preempt_request_b), nil)))
    );

    function newMsg(x, sid, pid) = ChannelMessage {body: tagged Tag_Data x, id: GlobalPortID {sid: sid, pid: pid}};

    function Action double_enq(x1, sid1, pid1, x2, sid2, pid2);
        return action
        in_a.enq(newMsg(x1, sid1, pid1));
        in_b.enq(newMsg(x2, sid2, pid2));
        endaction;
    endfunction 

    mkAutoFSM (
        par 
            seq 
                map.configure(0);
                double_enq(0, 0, 0, 1, 0, 1); 
                double_enq(2, 0, 0, 3, 0, 1);
                map.configure(1);
                double_enq(4, 0, 0, 5, 0, 1);
                double_enq(6, 0, 0, 7, 0, 1);
                double_enq(8, 1, 0, 9, 1, 1); 
                double_enq(10, 1, 0, 11, 1, 1);
                double_enq(12, 1, 0, 13, 1, 1);
                double_enq(14, 1, 0, 15, 1, 1);
                map.configure(2);
                double_enq(16, 2, 0, 17, 2, 1); 
                double_enq(18, 2, 0, 19, 2, 1);
                double_enq(20, 2, 0, 21, 2, 1);
                double_enq(22, 2, 0, 23, 2, 1);

                map.configure(0);
                double_enq(24, 0, 0, 25, 0, 1);
                double_enq(26, 0, 0, 27, 0, 1);

                map.configure(1);
                double_enq(28, 1, 0, 25, 1, 1);
                double_enq(30, 1, 0, 27, 1, 1);
            endseq 
            while (True) action 
                $display("output: ", fshow(out_a.first));
                out_a.deq;
            endaction 
        endpar 
    );
endmodule 