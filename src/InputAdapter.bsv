import FIFO::*;
import FIFOF::*;
import StmtFSM::*;
import FShow::*;
import GetPut::*;
import Types::*;

interface InputAdapter_IFC;
    interface Get#(ChannelMessage) get;
    interface GetS#(ChannelMessage) getS;
    method ActionValue#(MessageCtr) configure(StreamID sid_, MessageCtr ctr_);
endinterface

typedef enum {
    STORE_IDLE,
    STORE_CONFIGURED,
    STORE_PREEMPT
} StoreState deriving(Bits, Eq, FShow);

typedef enum {
    LOAD_IDLE,
    LOAD_PREEMPT_REQUEST,
    LOAD_PREEMPT,
    LOAD_CONFIGURED
} LoadState deriving(Bits, Eq, FShow);

module mkInputAdapter#(
    FIFO#(ChannelMessage) frominterconnect,
    Put#(GlobalPortID) preempt_request,
    GetS#(ChannelMessage) frompreempt,
    Put#(ChannelMessage) topreempt,
    PortID pid,
    String name
) (InputAdapter_IFC);

    Reg#(UInt#(64)) cc <- mkReg(0);

    Reg#(StreamID) sid[2] <- mkCReg(2, 0);
    Reg#(MessageCtr) ctr[2] <- mkCReg(2, 0);

    rule cc_plus;
        cc <= cc + 1;
    endrule

    rule loop if (frompreempt.first.id.sid != sid[1]);
        $display("Looping");
        topreempt.put(frompreempt.first);
        frompreempt.deq;
    endrule 

    rule loop2 if (frominterconnect.first.id.sid != sid[1]); 
        $display("Looping");
        topreempt.put(frominterconnect.first);
        frominterconnect.deq;
    endrule 

    rule disp_queues;
        $display("interconnect first: ", fshow(frominterconnect.first));
        $display(frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]);
    endrule 
// 
    rule disp_queues_2;
        $display("frompreempt first: ", fshow(frompreempt.first));
    endrule 

    PulseWire deq1 <- mkPulseWire;
    PulseWire deq2 <- mkPulseWire;

    rule deq1_ if (frompreempt.first.ctr == ctr[1] &&& frompreempt.first.id.sid == sid[1]);
        deq1.send();
    endrule 

    rule deq2_ if (frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]);
        deq2.send();
    endrule 

    interface Get get;
        method ActionValue#(ChannelMessage) get if (deq1 || deq2);
            $display("[CC: %2.2d] Get", cc);
            ChannelMessage x = unpack(0); 
            if (deq1) begin 
                x = frompreempt.first;
                frompreempt.deq;
            end else if (deq2) begin 
                x = frominterconnect.first;
                frominterconnect.deq;
            end 
            ctr[1] <= ctr[1] + 1;
            return x;  
        endmethod
    endinterface

    interface GetS getS;
        method Action deq if (deq1 || deq2);
            $display("[CC: %2.2d] Dequeue", cc);
            if (deq1) begin
                frompreempt.deq;
            end else if (deq2) begin 
                frominterconnect.deq;
            end 
            ctr[1] <= ctr[1] + 1;
        endmethod

        method ChannelMessage first if (deq1 || deq2);
            ChannelMessage next = unpack(0); 
            if (deq1) begin
                next = frompreempt.first;
            end else if (deq2) begin 
                next = frominterconnect.first;
            end 
            return next;
        endmethod
    endinterface

    method ActionValue#(MessageCtr) configure(StreamID sid_, MessageCtr ctr_);
        $display("[CC: %2.2d] Configured input to sid %d and ctr: %d, currently at %d", cc, sid_, ctr_, ctr[0]);
        sid[0] <= sid_;
        ctr[0] <= ctr_;
        preempt_request.put(GlobalPortID {sid: sid_, pid: pid});
        return ctr[0];
    endmethod
endmodule

module mkInputAdapterTest (Empty);
    FIFO#(ChannelMessage) interconnect <- mkFIFO();
    FIFO#(ChannelMessage) into_preempt <- mkSizedFIFO(10);
    FIFO#(ChannelMessage) from_preempt <- mkSizedFIFO(10);
    FIFO#(GlobalPortID) preemptrequest <- mkFIFO();

    Reg#(MessageCtr) t0 <- mkRegU;
    Reg#(MessageCtr) t1 <- mkRegU;

    function Action enq_to_ic(ChannelMessage x) = action
        interconnect.enq(x);
    endaction;

    let input_adapter <- mkInputAdapter(interconnect, toPut(preemptrequest), fifoToGetS(from_preempt), toPut(into_preempt), 0, "adapter");

    mkAutoFSM (
        par
            seq
                action 
                    let t <-  input_adapter.configure(0, 0);
                    t0 <= t;
                endaction 
                enq_to_ic(ChannelMessage {ctr: 0, id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0)});
                enq_to_ic(ChannelMessage {ctr: 1, id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0)});
                enq_to_ic(ChannelMessage {ctr: 2, id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0)});
                action 
                    let t <- input_adapter.configure(1, 0);
                    t1 <= t;
                endaction 
                enq_to_ic(ChannelMessage {ctr: 3, id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 3, 0)});
                enq_to_ic(ChannelMessage {ctr: 4, id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0)});
                enq_to_ic(ChannelMessage {ctr: 0, id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0)});
                enq_to_ic(ChannelMessage {ctr: 1, id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 6, 0)});
                enq_to_ic(ChannelMessage {ctr: 2, id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 7, 0)});
                enq_to_ic(ChannelMessage {ctr: 3, id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 8, 0)});
                enq_to_ic(ChannelMessage {ctr: 4, id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 9, 0)});
                noAction();
                action 
                    let x <- input_adapter.configure(0, t1);
                endaction 
            endseq
            seq
                while (True) action
                    let x <- input_adapter.get.get();
                    $display("Got x: ", fshow(x));
                endaction
            endseq
            seq 
                $display("Preemptrequest: ", fshow(preemptrequest.first));
                preemptrequest.deq();
                $display("Preemptrequest: ", fshow(preemptrequest.first));
                preemptrequest.deq();
                $display("Preemptrequest: ", fshow(preemptrequest.first));
                preemptrequest.deq();
                while (True) action 
                    let x = into_preempt.first;
                    from_preempt.enq(x);
                    // $display("Looping back", fshow(x));
                    into_preempt.deq;
                endaction 
            endseq 
        endpar
    );
endmodule