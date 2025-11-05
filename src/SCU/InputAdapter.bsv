import FIFO::*;
import FIFOF::*;
import StmtFSM::*;
import FShow::*;
import GetPut::*;
import Types::*;

interface InputAdapter_IFC;
    interface FIFOF#(ChannelMessage) fifof;
    method Action configure(Tuple2#(StreamID, MessageCtr) x);
    method MessageCtr get_ctr();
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
    Reg#(Maybe#(StreamID)) sid <- mkReg(tagged Invalid);
    Reg#(MessageCtr) ctr <- mkReg(0);
    PulseWire configuring <- mkPulseWire;
    PulseWire bypassing <- mkPulseWire;

    function Bool is_unblock(ChannelMessage msg);
        return case (msg.body) matches
            tagged Tag_Unblock .u: True;
            default: False;
        endcase;
    endfunction

    let can_deq = (
        frompreempt.notEmpty &&& frompreempt.first.ctr == ctr &&& isValid(sid) &&& frompreempt.first.id.sid == sid.Valid &&& !is_unblock(frompreempt.first)
        ) || (
        frominterconnect.notEmpty &&& frominterconnect.first.ctr == ctr &&& isValid(sid) &&& frominterconnect.first.id.sid == sid.Valid &&& !is_unblock(frominterconnect.first));

    (* descending_urgency = "loop_preempt_to_preempt, loop_unblock_preempt, loop_interconnect_to_preempt, loop_unblock_interconnect" *)
    rule loop_preempt_to_preempt if (!configuring &&& frompreempt.notEmpty &&& isValid(sid) &&& frompreempt.first.id.sid != sid.Valid &&& topreempt.notFull);
        $display("Looping back from preempt: My SID is %s, but input is: %s", fshow(sid.Valid), fshow(frompreempt.first));
        frompreempt.deq;
        topreempt.enq(frompreempt.first);
        bypassing.send(); 
    endrule

    rule loop_unblock_preempt if (!configuring &&& frompreempt.notEmpty &&& unblock_token_out.notFull &&& isValid(sid) &&& frompreempt.first.id.sid == sid.Valid &&& frompreempt.first.body matches tagged Tag_Unblock .u);
        $display("Unblocking from preempt");
        frompreempt.deq;
        unblock_token_out.enq(u);
        bypassing.send(); 
    endrule

    rule loop_interconnect_to_preempt if (!configuring &&& frominterconnect.notEmpty &&& unblock_token_out.notFull &&& isValid(sid) &&& frominterconnect.first.id.sid != sid.Valid &&& topreempt.notFull);
        $display("Looping back from interconnect into preempt: My SID is %s, but input is: %s", fshow(sid.Valid), fshow(frominterconnect.first));
        frominterconnect.deq;
        topreempt.enq(frominterconnect.first);
        bypassing.send(); 
    endrule

    rule loop_unblock_interconnect if (!configuring &&& frominterconnect.notEmpty &&& unblock_token_out.notFull &&& frominterconnect.first.body matches tagged Tag_Unblock .u);
        $display("Unblocking from interconnect");
        frominterconnect.deq;
        unblock_token_out.enq(u);
        bypassing.send(); 
    endrule

    // rule unblock_at_input if (frominterconnect.first.body matches tagged Tag_Unblock .u); 
    //     $display("UNBLOCK ARRIVED AT CU INPUT");
    // endrule 

    rule input_print_first;
        
    endrule 

    interface FIFOF fifof;
        method Action deq if (can_deq &&& !configuring &&& !bypassing);
            ChannelMessage x = unpack(0); 
            if (frompreempt.notEmpty) begin 
                if (frompreempt.first.ctr == ctr &&& isValid(sid) &&& frompreempt.first.id.sid == sid.Valid) begin
                    frompreempt.deq;
                end 
            end else if (frominterconnect.notEmpty &&& frominterconnect.first.ctr == ctr &&& isValid(sid) &&& frominterconnect.first.id.sid == sid.Valid) begin 
                frominterconnect.deq;
            end
            $display("Dequeued input message in input adapter.");
            ctr <= ctr + 1;
        endmethod

        method ChannelMessage first if (can_deq &&& !configuring &&& !bypassing);
            ChannelMessage x = unpack(0); 
            if (frompreempt.notEmpty) begin 
                if (frompreempt.first.ctr == ctr &&& isValid(sid) &&& frompreempt.first.id.sid == sid.Valid) begin
                    x = frompreempt.first;
                end 
            end else if (frominterconnect.first.ctr == ctr &&& isValid(sid) &&& frominterconnect.first.id.sid == sid.Valid) begin 
                x = frominterconnect.first;
            end
            return x;  
        endmethod

        method Bool notEmpty;
            return can_deq &&& !configuring &&& !bypassing;
        endmethod 

    endinterface

    method Action configure(Tuple2#(StreamID, MessageCtr) x);
        let {sid_, ctr_} = x;
        $display("Configured input to sid %d and ctr: %d, currently at %d", sid_.id, ctr_, ctr);
        sid <= tagged Valid sid_;
        ctr <= ctr_;
        preempt_request.enq(GlobalPortID {sid: sid_, pid: pid});
        configuring.send();
    endmethod

    method MessageCtr get_ctr();
        return ctr;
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
                    
                    input_adapter.configure(tuple2(sid_zero, 0));
                    t0 <= input_adapter.get_ctr();
                endaction 
                enq_to_ic(ChannelMessage {ctr: 0, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0)});
                enq_to_ic(ChannelMessage {ctr: 1, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0)});
                enq_to_ic(ChannelMessage {ctr: 2, id: GlobalPortID {sid: sid_zero, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0)});
                action 
                    input_adapter.configure(tuple2(sid_one, 0));
                    t1 <= input_adapter.get_ctr();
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
                    let x <- input_adapter.configure(tuple2(sid_zero, t1));
                endaction 
            endseq
            seq
                while (True) action
                    let x = input_adapter.fifof.first();
                    input_adapter.fifof.deq();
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