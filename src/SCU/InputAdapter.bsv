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
    FIFOF#(ChannelMessage) frominterconnect,
    FIFOF#(GlobalPortID) preempt_request,
    FIFOF#(ChannelMessage) frompreempt,
    FIFOF#(ChannelMessage) topreempt,
    FIFOF#(StreamID) unblock_token_out,
    PortID pid,
    String name
) (InputAdapter_IFC);
    let sid_zero = InstructionIdx { id: 0, compute_type: ComputeType_IO };
    Reg#(StreamID) sid[2] <- mkCReg(2, sid_zero);
    Reg#(MessageCtr) ctr[2] <- mkCReg(2, 0);
    Wire#(Bool) w <- mkDWire(True);

    let can_deq = (frompreempt.notEmpty &&& frompreempt.first.ctr == ctr[1] &&& frompreempt.first.id.sid == sid[1]) || 
                (frominterconnect.notEmpty &&& frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]);

    rule loop if (w);
        if (frompreempt.notEmpty &&& topreempt.notFull) begin 
            if (frompreempt.first.id.sid != sid[1]) begin 
                frompreempt.deq;
                topreempt.enq(frompreempt.first);
            end else if (frompreempt.first.id.sid == sid[1] &&& frompreempt.first.body matches tagged Tag_Unblock) begin 
                frompreempt.deq;
                unblock_token_out.enq(frompreempt.first.id.sid);
            end 
        end else if (frominterconnect.notEmpty &&& topreempt.notFull) begin
            if (frominterconnect.first.id.sid != sid[1]) begin 
                frominterconnect.deq;
                topreempt.enq(frominterconnect.first);
            end else if (frominterconnect.first.id.sid == sid[1] &&& frominterconnect.first.body matches tagged Tag_Unblock) begin 
                frominterconnect.deq;
                unblock_token_out.enq(frominterconnect.first.id.sid);
            end 
        end
    endrule

    interface Get get;
        method ActionValue#(ChannelMessage) get if (can_deq);
            w <= False;
            ChannelMessage x = unpack(0); 
            if (frompreempt.notEmpty) begin 
                if (frompreempt.first.ctr == ctr[1] &&& frompreempt.first.id.sid == sid[1]) begin
                    x = frompreempt.first;
                    frompreempt.deq;
                end 
            end else if (frominterconnect.notEmpty &&& frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]) begin 
                x = frominterconnect.first;
                frominterconnect.deq;
            end
            ctr[1] <= ctr[1] + 1;
            return x;  
        endmethod
    endinterface

    interface GetS getS;
        method Action deq if (can_deq);
            w <= False;
            ChannelMessage x = unpack(0); 
            if (frompreempt.notEmpty) begin 
                if (frompreempt.first.ctr == ctr[1] &&& frompreempt.first.id.sid == sid[1]) begin
                    frompreempt.deq;
                end 
            end else if (frominterconnect.notEmpty &&& frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]) begin 
                frominterconnect.deq;
            end
            ctr[1] <= ctr[1] + 1;
        endmethod

        method ChannelMessage first if (can_deq);
            ChannelMessage x = unpack(0); 
            if (frompreempt.notEmpty) begin 
                if (frompreempt.first.ctr == ctr[1] &&& frompreempt.first.id.sid == sid[1]) begin
                    x = frompreempt.first;
                end 
            end else if (frominterconnect.first.ctr == ctr[1] &&& frominterconnect.first.id.sid == sid[1]) begin 
                x = frominterconnect.first;
            end
            return x;  
        endmethod
    endinterface

    method ActionValue#(MessageCtr) configure(StreamID sid_, MessageCtr ctr_);
        $display("Configured input to sid %d and ctr: %d, currently at %d", sid_, ctr_, ctr[0]);
        sid[0] <= sid_;
        ctr[0] <= ctr_;
        preempt_request.enq(GlobalPortID {sid: sid_, pid: pid});
        return ctr[0];
    endmethod
endmodule

module mkInputAdapterTest (Empty);
    FIFOF#(ChannelMessage) interconnect <- mkFIFOF();
    FIFOF#(ChannelMessage) into_preempt <- mkSizedFIFOF(10);
    FIFOF#(ChannelMessage) from_preempt <- mkSizedFIFOF(10);
    FIFOF#(GlobalPortID) preemptrequest <- mkFIFOF();
    let unblocked <- mkFIFOF();

    Reg#(MessageCtr) t0 <- mkRegU;
    Reg#(MessageCtr) t1 <- mkRegU;

    function Action enq_to_ic(ChannelMessage x) = action
        interconnect.enq(x);
    endaction;

    let input_adapter <- mkInputAdapter(interconnect, preemptrequest, from_preempt, into_preempt, unblocked, 0, "adapter");
    let sid_zero = InstructionIdx { id: 0, compute_type: ComputeType_IO };
    let sid_one = InstructionIdx { id: 1, compute_type: ComputeType_IO };

    mkAutoFSM (
        par
            seq
                action 
                    
                    let t <-  input_adapter.configure(sid_zero, 0);
                    t0 <= t;
                endaction 
                enq_to_ic(ChannelMessage {ctr: 0, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0)});
                enq_to_ic(ChannelMessage {ctr: 1, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0)});
                enq_to_ic(ChannelMessage {ctr: 2, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0)});
                action 
                    let t <- input_adapter.configure(sid_one, 0);
                    t1 <= t;
                endaction 
                enq_to_ic(ChannelMessage {ctr: 3, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 3, 0)});
                enq_to_ic(ChannelMessage {ctr: 4, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0)});
                enq_to_ic(ChannelMessage {ctr: 0, id: GlobalPortID {sid: sid_one, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0)});
                enq_to_ic(ChannelMessage {ctr: 1, id: GlobalPortID {sid: sid_one, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 6, 0)});
                enq_to_ic(ChannelMessage {ctr: 2, id: GlobalPortID {sid: sid_one, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 7, 0)});
                enq_to_ic(ChannelMessage {ctr: 3, id: GlobalPortID {sid: sid_one, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 8, 0)});
                enq_to_ic(ChannelMessage {ctr: 4, id: GlobalPortID {sid: sid_one, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 9, 0)});
                noAction();
                action 
                    let x <- input_adapter.configure(sid_zero, t1);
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