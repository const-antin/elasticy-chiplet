import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import InputAdapter::*;
import StmtFSM::*;
import Types::*;
import RegFileOfFIFOs::*;
import FIFONto1::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Connectable::*;

interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_ports
    );

    interface RecvCommit#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request;
    interface SendCommit#(DataFlit) from_preempt;
    interface RecvCommit#(DataFlit) into_preempt;
    method Bool is_initialized();
endinterface

module mkPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(TLog#(num_ports)) locationToLinear(XLoc x, YLoc y)
) (PreemptionTable_IFC#(num_entries, depth, num_ports))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, depth),
        Add#(c__, TLog#(num_entries), TLog#(TMul#(num_entries, depth))),
        Add#(d__, TLog#(TAdd#(depth, 1)), TLog#(TMul#(num_entries, depth))),
        Add#(e__, TLog#(num_ports), 32),  // Ensure we can fit num_ports in computation
        Add#(f__, 16, 32),                 // Ensure we can extend sid.id to 32 bits
        Add#(g__, TLog#(num_entries), 32) // Ensure we can truncate result to num_entries
    );

    RecvCommitToFIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(DataFlit) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(DataFlit) into_preempt_recv <- mkRecvCommitToFIFOF;

    // Use RegFileOfFIFOs for storage
    RegFileOfFIFOs#(num_entries, depth, ChannelMessage) storage <- mkRegFileOfFIFOs();

    // Track which FIFO each port should read from
    Reg#(Vector#(num_ports, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read <- mkReg(replicate(tagged Invalid));

    // Initialize all FIFOs in storage to empty state
    Reg#(Bool) cleared <- mkReg(False);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(TLog#(num_entries))) init_idx <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule ccplus;
        cc <= cc + 1;
    endrule

    rule initialize if (!initialized && !cleared);
        storage.clear(truncate(init_idx));
        if (init_idx == fromInteger(valueOf(num_entries) - 1)) begin
            cleared <= True;
            init_idx <= 0;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule send_dividers if (!initialized && cleared);
        storage.enq(truncate(init_idx), ChannelMessage {body: tagged Tag_Divider, id: storageLocationToId(init_idx)});
        if (init_idx == fromInteger(valueOf(num_entries) - 1)) begin
            initialized <= True;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule handle_input if (initialized); 
        let in = into_preempt_recv.fifof.first();
        let loc = idToStorageLocation(in.data.id);
        if (storage.notFull(loc)) begin
            storage.enq(loc, in.data);
            into_preempt_recv.fifof.deq();
            $display("[CC: %d] PreemptionTable: Stored message to FIFO %d for port %d, msg: %s", cc, loc, fshow(in));
        end else begin 
            $display("[CC: %d] PreemptionTable: Storage full for port %d", cc);
        end 
    endrule

    // (* preempts = "handle_input, handle_request" *)
    // (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_request if (initialized); 
        let req = preempt_request_recv.fifof.first();
        $display("[CC: %d] PreemptionTable: Handling request from port %d for %s", cc, locationToLinear(req.fst, req.snd.fst), fshow(req));
        preempt_request_recv.fifof.deq();
        let new_active_read = active_read;
        new_active_read[locationToLinear(req.fst, req.snd.fst)] = tagged Valid req;
        active_read <= new_active_read;
    endrule 

    function entry_is_active(x) = isValid(x);
    function find_active(x) = findIndex(entry_is_active, x);

    // (* preempts = "handle_output, handle_input" *)
    (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_output if (initialized &&& find_active(active_read) matches tagged Valid .i);
        let {x, y, id} = active_read[i].Valid;
        let is_empty = !storage.notEmpty(idToStorageLocation(id));
        if (is_empty) begin 
            active_read[i] <= tagged Invalid;
            $display("[CC: %d] PreemptionTable: Port %0d: Storage empty, deactivating", cc, i);
        end else begin 
            let loc = idToStorageLocation(id);
            let next = storage.first(loc);
            storage.deq(loc);
            from_preempt_send.fifof.enq(DataFlit {data: next, src_x: x, src_y: y, x: x, y: y});
            $display("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", cc, i, loc, fshow(next));
        end 
    endrule

    method Bool is_initialized();
        return initialized;
    endmethod

    interface RecvCommit preempt_request = preempt_request_recv.recv;
    interface SendCommit from_preempt = from_preempt_send.send;
    interface RecvCommit into_preempt = into_preempt_recv.recv;
endmodule

typedef 2 NUM_PORTS_TEST;
typedef 10 NUM_ENTRIES_TEST;
module mkPreemptionTableTest(Empty); 

    function idToStorageLocation(x) = truncate(x.sid.id);
    function storageLocationToId(x) = GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_CU}, pid: 0};
    function locationToLinear(x, y) = 1;
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_PORTS_TEST) preemption_table <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);

    FIFOF#(DataFlit) into_preempt <- mkFIFOF();
    FIFOF#(DataFlit) from_preempt <- mkFIFOF();
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request <- mkFIFOF();
    
    FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataFlit) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(DataFlit) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq     
            preempt_request_send.fifof.enq(tuple3(0, 0, GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}));
            action 
                $display("Got from preemption table: ", fshow(from_preempt_recv.fifof.first()));
                from_preempt_recv.fifof.deq();
            endaction 

            into_preempt_send.fifof.enq(DataFlit {data: ChannelMessage {body: tagged Tag_Inner tuple3(tagged Tag_Tile 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}}, src_x: 0, src_y: 0, x: 0, y: 0});
            into_preempt_send.fifof.enq(DataFlit {data: ChannelMessage {body: tagged Tag_Divider, id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}}, src_x: 0, src_y: 0, x: 0, y: 0});

            noAction();
            noAction();
            preempt_request_send.fifof.enq(tuple3(0, 0, GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}));

            repeat (2)
                action 
                    $display("Got from preemption table: ", fshow(from_preempt_recv.fifof.first()));
                    from_preempt_recv.fifof.deq();
                endaction 


        endseq
    );
endmodule 