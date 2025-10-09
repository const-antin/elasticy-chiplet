import FIFO::*;
import FIFOF::*;
import StmtFSM::*;
import FShow::*;
import GetPut::*;
import Types::*;

typedef 2 NUM_PORTS;

typedef union tagged {
    ChannelMessage Tag_Storing;
    GlobalPortID Tag_Drained;
} IntoPreemptMessage deriving (Bits, Eq, FShow);

typedef union tagged {
    ChannelMessage Tag_Loading;
    GlobalPortID Tag_Drained;
} FromPreemptMessage deriving (Bits, Eq, FShow);

interface InputAdapter_IFC;
    interface Get#(ChannelMessage) get;
    interface GetS#(ChannelMessage) getS;
    method Action configure(StreamID sid);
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
    GetS#(FromPreemptMessage) frompreempt,
    Put#(IntoPreemptMessage) topreempt,
    PortID pid,
    String name
) (InputAdapter_IFC);

    Reg#(LoadState)  load_state  <- mkReg(LOAD_IDLE);
    Reg#(StoreState) store_state <- mkReg(STORE_IDLE);
    
    Reg#(StreamID) sid <- mkReg(0);
    Reg#(StreamID) old_sid <- mkReg(0);

    // rule display_state;
    //     $display("%s, Load_state: ", name, fshow(load_state));
    //     $display("%s, Load_state: ", name, fshow(store_state));
    // endrule 

    rule preempt_handle_drain if (load_state == LOAD_PREEMPT &&& frompreempt.first matches tagged Tag_Drained .x);
        // $display("PID %d, LOAD_PREEMPT -> LOAD_CONFIGURED", pid);
        load_state <= LOAD_CONFIGURED;
        frompreempt.deq;
    endrule 

    rule store_preempt if (store_state == STORE_PREEMPT);
        if (frominterconnect.first.id.sid == sid) begin // We're finally getting data for the new configuration
            // $display("PID %d, STORE_PREEMPT -> STORE_CONFIGURED", pid);
            store_state <= STORE_CONFIGURED;
            topreempt.put(tagged Tag_Drained GlobalPortID {sid: old_sid, pid: pid}); // Insert divider to finish data stored to preemption table.
        end else begin
            topreempt.put(tagged Tag_Storing frominterconnect.first);
            frominterconnect.deq;
        end
    endrule

    rule store_preempt_but_blocked if (store_state == STORE_PREEMPT);
        if (frominterconnect.first.id.sid == sid) begin // We're finally getting data for the new configuration
            // $display("PID %d, STORE_PREEMPT -> STORE_CONFIGURED but BLOCKED", pid);
        end else begin 
            let sid_ = frominterconnect.first.id.sid;
            // $display("PID %d, STORE_PREEMPT -> STORE_CONFIGURED has different SID: ", pid, fshow(frominterconnect.first));
        end 
    endrule 

    rule load_preempt if (load_state == LOAD_PREEMPT_REQUEST); // TODO: We could technically combine the last store and the first load.. 
        let addr = GlobalPortID {sid:sid, pid:pid};
        // $display("Putting preempt request for ", fshow(addr));
        preempt_request.put(addr);
        load_state <= LOAD_PREEMPT;
        // $display("PID %d, LOAD_PREEMPT_REQUEST -> LOAD_PREEMPT", pid);
    endrule 

    interface Get get;
        method ActionValue#(ChannelMessage) get if (load_state == LOAD_CONFIGURED && store_state == STORE_CONFIGURED && frominterconnect.first.id.sid == sid || load_state == LOAD_PREEMPT);
            ChannelMessage next; 
            if (load_state == LOAD_PREEMPT &&& frompreempt.first matches tagged Tag_Loading .l) begin 
                next = l;
                frompreempt.deq;
            end else begin 
                next = frominterconnect.first;
                frominterconnect.deq;
            end
            return next;
        endmethod
    endinterface

    interface GetS getS;
        method Action deq if (load_state == LOAD_CONFIGURED && store_state == STORE_CONFIGURED && frominterconnect.first.id.sid == sid || load_state == LOAD_PREEMPT);
            ChannelMessage next; 
            if (load_state == LOAD_PREEMPT &&& frompreempt.first matches tagged Tag_Loading .l) begin 
                frompreempt.deq;
            end else begin 
                frominterconnect.deq;
            end
        endmethod

        method ChannelMessage first if (load_state == LOAD_CONFIGURED && store_state == STORE_CONFIGURED && frominterconnect.first.id.sid == sid || load_state == LOAD_PREEMPT);
            ChannelMessage next; 
            if (load_state == LOAD_PREEMPT &&& frompreempt.first matches tagged Tag_Loading .l) begin 
                next = l;
            end else begin 
                next = frominterconnect.first;
            end
            return next;
        endmethod
    endinterface

    method Action configure(StreamID sid_) if ((load_state == LOAD_CONFIGURED || load_state == LOAD_IDLE) && ((store_state == STORE_CONFIGURED) || (store_state == STORE_IDLE)));
        // $display("%s: Configuring input to %d", name, sid_);
        sid <= sid_;
        old_sid <= sid;
        if (store_state == STORE_IDLE && load_state == LOAD_IDLE) begin
            store_state <= STORE_CONFIGURED;
            load_state <= LOAD_PREEMPT_REQUEST;
        end else begin
            store_state <= STORE_PREEMPT;
            load_state <= LOAD_PREEMPT_REQUEST;
        end
    endmethod
endmodule

module mkInputAdapterTest (Empty);
    FIFO#(ChannelMessage) interconnect <- mkFIFO();
    FIFO#(IntoPreemptMessage) into_preempt <- mkSizedFIFO(10);
    FIFO#(FromPreemptMessage) from_preempt <- mkSizedFIFO(10);
    FIFO#(GlobalPortID) preemptrequest <- mkFIFO();

    function Action enq_to_ic(ChannelMessage x) = action
        interconnect.enq(x);
    endaction;

    let input_adapter <- mkInputAdapter(interconnect, toPut(preemptrequest), fifoToGetS(from_preempt), toPut(into_preempt), 0, "adapter");

    mkAutoFSM (
        par
            seq
                input_adapter.configure(0);
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0)});
                input_adapter.configure(1);
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 3, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 0, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 6, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 7, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 8, 0)});
                enq_to_ic(ChannelMessage {id: GlobalPortID {sid: 1, pid: 0}, body: tagged Tag_Data tuple2(tagged Tag_Tile 9, 0)});
                input_adapter.configure(0);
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
                from_preempt.enq(tagged Tag_Drained GlobalPortID {sid: 0, pid: 0});
                $display("Preemptrequest: ", fshow(preemptrequest.first));
                preemptrequest.deq();
                from_preempt.enq(tagged Tag_Drained GlobalPortID {sid: 1, pid: 0});
                $display("Preemptrequest: ", fshow(preemptrequest.first));
                preemptrequest.deq();
                while (True) action 
                    let x = into_preempt.first;
                    if (x matches tagged Tag_Storing .v) begin
                        from_preempt.enq(tagged Tag_Loading v);
                    end else if (x matches tagged Tag_Drained .z) begin 
                        $display("Received a drained tag for ", z);
                        from_preempt.enq(tagged Tag_Drained z);
                    end else begin 
                    end 
                    into_preempt.deq;
                endaction 
            endseq 
        endpar
    );
endmodule