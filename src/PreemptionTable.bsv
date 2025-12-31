import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import Parameters::*;
import StmtFSM::*;
import Types::*;
import RegFileOfFIFOs::*;
import FIFONto1::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Connectable::*;

// Each instance of the PreemptionTable is responsible for all resource types,
// but only a single port
interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_resources
    );

    interface RecvCommit#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request;
    interface SendCommit#(DataWithTarget) from_preempt;
    interface RecvCommit#(ChannelMessage) into_preempt;
    method Bool is_initialized();
endinterface

module mkPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (PreemptionTable_IFC#(num_entries, depth, num_resources))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, depth),
        Add#(c__, TLog#(num_entries), TLog#(TMul#(num_entries, depth))),
        Add#(d__, TLog#(TAdd#(depth, 1)), TLog#(TMul#(num_entries, depth))),
        Add#(e__, TLog#(num_resources), 32),  // Ensure we can fit num_resources in computation
        Add#(f__, 16, 32),                 // Ensure we can extend sid.id to 32 bits
        Add#(g__, TLog#(num_entries), 32) // Ensure we can truncate result to num_entries
    );

    RecvCommitToFIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(DataWithTarget) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(ChannelMessage) into_preempt_recv <- mkRecvCommitToFIFOF;

    // Use RegFileOfFIFOs for storage
    RegFileOfFIFOs#(num_entries, depth, ChannelMessage) storage <- mkRegFileOfFIFOs();

    // Track which FIFO each port should read from
    Reg#(Vector#(num_resources, Maybe#(Tuple3#(XLoc, YLoc, GlobalPortID)))) active_read <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(num_entries, Bool)) sent_divider <- mkReg(replicate(True));

    // Initialize all FIFOs in storage to empty state
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(TLog#(num_entries))) init_idx <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule ccplus;
        cc <= cc + 1;
    endrule

    rule initialize if (!initialized);
        storage.clear(truncate(init_idx));
        if (init_idx == fromInteger(valueOf(num_entries) - 1)) begin
            initialized <= True;
            init_idx <= 0;
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule handle_input if (initialized); 
        let in = into_preempt_recv.fifof.first();
        let loc = idToStorageLocation(in.id);
        if (storage.notFull(loc)) begin
            storage.enq(loc, in);
            into_preempt_recv.fifof.deq();
            $display("[CC: %d] PreemptionTable: Stored message to FIFO %d for port %d, msg: %s", cc, loc, fshow(in));
        end else begin 
            $display("[CC: %d] PreemptionTable: Storage full for port %d, input: ", cc, loc, fshow(in));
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
        let new_sent_divider = sent_divider;
        new_sent_divider[idToStorageLocation(req.snd.snd)] = False;
        sent_divider <= new_sent_divider;
        active_read <= new_active_read;
    endrule 

    function entry_is_active(x) = isValid(x);
    function find_active(x) = findIndex(entry_is_active, x);

    // (* preempts = "handle_output, handle_input" *)

    // This rule now has to find a location that 
    // (1) is an active read 
    // (2) is either not empty or
    // (3) has not sent a divider yet

    function find_output_candidate(x);
        if (isValid(x)) begin 
            let {x, y, id} = x.Valid;
            let is_empty = !storage.notEmpty(idToStorageLocation(id));
            let divider_not_sent = !sent_divider[idToStorageLocation(id)];
            return is_empty && divider_not_sent || !is_empty;
        end else begin 
            return False;
        end
    endfunction 

    (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_output if (initialized &&& cc % 10 == 0 &&& findIndex(find_output_candidate, active_read) matches tagged Valid .i);
        let {x, y, id} = active_read[i].Valid;
        let has_data = storage.notEmpty(idToStorageLocation(id));
        let loc = idToStorageLocation(id);
        let divider_not_sent = !sent_divider[loc];
        if (!has_data && divider_not_sent) begin 
            from_preempt_send.fifof.enq(DataWithTarget {data: ChannelMessage {body: tagged Tag_Divider, id: id}, x: x, y: y});
            sent_divider[loc] <= True;
            $display("[CC: %d] PreemptionTable: Port %0d: Storage empty, deactivating", cc, i);
        end else if (has_data && !divider_not_sent) begin 
            let next = storage.first(loc);
            
            if (next.body matches tagged Tag_Request) begin // legal 
            end else if (next.body matches tagged Tag_Divider) begin // legal
            end else begin 
                // illegal
                $display("[CC: %d] PreemptionTable: Port %0d: Storage not empty, divider already sent", cc, i);
                $display("This should not happen. The compute unit will not resume at the right position.");
                $finish(-1);
            end

            storage.deq(loc);
            from_preempt_send.fifof.enq(DataWithTarget {data: next, x: x, y: y});
            $display("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", cc, i, loc, fshow(next));

        end else if (has_data) begin
            let next = storage.first(loc);
            storage.deq(loc);
            from_preempt_send.fifof.enq(DataWithTarget {data: next, x: x, y: y});
            $display("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", cc, i, loc, fshow(next));
        end else begin 
            $display("Handle_request: Error");
            $finish(-1);
        end 
    endrule

    method Bool is_initialized();
        return initialized;
    endmethod

    interface RecvCommit preempt_request = preempt_request_recv.recv;
    interface SendCommit from_preempt = from_preempt_send.send;
    interface RecvCommit into_preempt = into_preempt_recv.recv;
endmodule

interface MultiPortPreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_resources,
    numeric type num_ports
);
    interface Vector#(num_ports, RecvCommit#(Tuple3#(XLoc, YLoc, GlobalPortID))) preempt_request;
    interface Vector#(num_ports, SendCommit#(DataWithTarget)) from_preempt;
    interface Vector#(num_ports, RecvCommit#(ChannelMessage)) into_preempt;
    method Bool is_initialized();
endinterface

module mkMultiPortPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x),
    function GlobalPortID storageLocationToId(UInt#(TLog#(num_entries)) x),
    function UInt#(32) locationToLinear(XLoc x, YLoc y)
) (MultiPortPreemptionTable_IFC#(num_entries, depth, num_resources, num_ports))
    provisos(
        Add#(a__, 1, num_entries),
        Add#(b__, 1, depth),
        Add#(c__, TLog#(num_entries), TLog#(TMul#(num_entries, depth))),
        Add#(d__, TLog#(TAdd#(depth, 1)), TLog#(TMul#(num_entries, depth))),
        Add#(e__, TLog#(num_resources), 32),
        Add#(f__, TLog#(num_entries), 32)
    );
    Vector#(num_ports, PreemptionTable_IFC#(num_entries, depth, num_resources)) preemption_tables <- replicateM(mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear));
    
    function get_preempt_request(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.preempt_request;
    endfunction
    function get_from_preempt(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.from_preempt;
    endfunction
    function get_into_preempt(x);
        PreemptionTable_IFC#(num_entries, depth, num_resources) y = x;
        return y.into_preempt;
    endfunction
    function Bool is_not_initialized(PreemptionTable_IFC#(num_entries, depth, num_resources) x);
        return !x.is_initialized();
    endfunction

    interface preempt_request = map(get_preempt_request, preemption_tables);
    interface from_preempt = map(get_from_preempt, preemption_tables);
    interface into_preempt = map(get_into_preempt, preemption_tables);
    method Bool is_initialized();
        Vector#(num_ports, Bool) not_initialized_vec = map(is_not_initialized, preemption_tables);
        function Bool is_false(Bool x) = !x;
        return all(is_false, not_initialized_vec);
    endmethod
endmodule

typedef 2 NUM_RESOURCES_TEST;
typedef 10 NUM_ENTRIES_TEST;

// Synthesized version of PreemptionTable for testing
(* synthesize *)
module mkPreemptionTableSynth(PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST));
    function idToStorageLocation(x) = truncate(x.sid.id);
    function storageLocationToId(x) = GlobalPortID {sid: StreamID {id: extend(x), compute_type: ComputeType_CU}, pid: 0};
    function locationToLinear(x, y) = 1;
    
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) _ifc <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return _ifc;
endmodule

module mkPreemptionTableTest(Empty); 
    PreemptionTable_IFC#(NUM_ENTRIES_TEST, 5, NUM_RESOURCES_TEST) preemption_table <- mkPreemptionTableSynth;

    FIFOF#(ChannelMessage) into_preempt <- mkFIFOF();
    FIFOF#(DataWithTarget) from_preempt <- mkFIFOF();
    FIFOF#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request <- mkFIFOF();
    
    FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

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

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});

            noAction();
            noAction();
            preempt_request_send.fifof.enq(tuple3(0, 0, GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}));

            repeat (2)
                action 
                    $display("Got from preemption table: ", fshow(from_preempt_recv.fifof.first()));
                    from_preempt_recv.fifof.deq();
                endaction 

            into_preempt_send.fifof.enq(ChannelMessage {body: tagged Tag_Unblock unpack(0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_CU}, pid: 0}});
            action 
                $display("Got from preemption table: ", fshow(from_preempt_recv.fifof.first()));
                from_preempt_recv.fifof.deq();
            endaction 

        endseq
    );
endmodule 


typedef 80 FABRIC_NUM_ENTRIES;
typedef 15 FABRIC_DEPTH;
typedef 19 FABRIC_NUM_RESOURCES;
typedef 20 MAX_STREAM_IDS_PER_TYPE;  // Maximum stream IDs per compute type (IO, CU, MU, MMU, PMU)

function UInt#(32) locationToLinear(XLoc x, YLoc y);
    UInt#(32) x_val = extend(unpack(pack(x)));
    UInt#(32) y_val = extend(unpack(pack(y)));
    if (x_val == 0) begin
        // IO units: y=1->0, y=2->1, y=3->2
        return y_val - 1;
    end else if (x_val == 1) begin
        // ComputeDirect: y=0->3, y=1->4, y=2->5, y=3->6
        return 3 + y_val;
    end else if (x_val == 2) begin
        // Meta: y=0->7, y=1->8, y=2->9, y=3->10
        return 7 + y_val;
    end else if (x_val == 3) begin
        // Matmul: y=0->11, y=1->12, y=2->13, y=3->14
        return 11 + y_val;
    end else begin // x_val == 4
        // PMU: y=0->15, y=1->16, y=2->17, y=3->18
        return 15 + y_val;
    end
endfunction

function UInt#(TLog#(FABRIC_NUM_ENTRIES)) idToStorageLocation(GlobalPortID x);
    // Account for compute_type to avoid collisions between different compute types
    // Use offsets based on MAX_STREAM_IDS_PER_TYPE
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    UInt#(32) base_offset = case (x.sid.compute_type) matches
        ComputeType_IO: return 0;
        ComputeType_CU: return max_per_type;
        ComputeType_MU: return 2 * max_per_type;
        ComputeType_MMU: return 3 * max_per_type;
        ComputeType_PMU: return 4 * max_per_type;
        default: return 0;
    endcase;
    return truncate(base_offset + extend(x.sid.id));
endfunction

function GlobalPortID storageLocationToId(UInt#(TLog#(FABRIC_NUM_ENTRIES)) x);
    // Reverse mapping - determine compute_type from storage location
    UInt#(32) loc = extend(x);
    UInt#(32) max_per_type = fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE));
    ComputeType ct = (loc < max_per_type) ? ComputeType_IO :
                     (loc < 2 * max_per_type) ? ComputeType_CU :
                     (loc < 3 * max_per_type) ? ComputeType_MU :
                     (loc < 4 * max_per_type) ? ComputeType_MMU : ComputeType_PMU;
    UInt#(32) base_offset = (loc < max_per_type) ? 0 :
                            (loc < 2 * max_per_type) ? max_per_type :
                            (loc < 3 * max_per_type) ? 2 * max_per_type :
                            (loc < 4 * max_per_type) ? 3 * max_per_type : 4 * max_per_type;
    return GlobalPortID {sid: StreamID {id: truncate(loc - base_offset), compute_type: ct}, pid: 0};
endfunction

// Synthesized version of PreemptionTable for testing
(* synthesize *)
module mkPreemptionTableSynth2(PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES));
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) p_table <- mkPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p_table;
endmodule

// Test case matching the exact trace from the log
module mkPreemptionTableFabricTest(Empty);
    PreemptionTable_IFC#(FABRIC_NUM_ENTRIES, FABRIC_DEPTH, FABRIC_NUM_RESOURCES) preemption_table <- mkPreemptionTableSynth2;

    FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID)) preempt_request_send <- mkFIFOFToSendCommit();
    RecvCommitToFIFOF#(DataWithTarget) from_preempt_recv <- mkRecvCommitToFIFOF();
    FIFOFToSendCommit#(ChannelMessage) into_preempt_send <- mkFIFOFToSendCommit();

    mkConnection(preemption_table.preempt_request, preempt_request_send.send);
    mkConnection(preemption_table.from_preempt, from_preempt_recv.recv);
    mkConnection(preemption_table.into_preempt, into_preempt_send.send);

    mkAutoFSM(
        seq
            // Wait for initialization
            await(preemption_table.is_initialized());
            
            // Test 1: Request for IO, id 0 from port (0, 1) -> port 0
            // locationToLinear(0, 1) = 1 - 1 = 0
            $display("=== Test 1: Request for IO id 0 from (0,1) -> should get Tag_Divider ===");
            preempt_request_send.fifof.enq(tuple3(0, 1, GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}));
            action
                let response = from_preempt_recv.fifof.first();
                $display("Got response: ", fshow(response));
                if (response.data.body matches tagged Tag_Divider) begin
                    $display("Test 1 PASSED: Got Tag_Divider for empty FIFO");
                end else begin
                    $display("Test 1 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            noAction();
            
            // Test 2: Request from (2, 0) for MU id 1 -> port 7
            // locationToLinear(2, 0) = 7 + 0 = 7
            // idToStorageLocation for MU id 1 = 2 * MAX_STREAM_IDS_PER_TYPE + 1
            $display("=== Test 2: Request from (2,0) for MU id 1 -> port 7 -> should get Tag_Divider ===");
            preempt_request_send.fifof.enq(tuple3(2, 0, GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_MU}, pid: 0}));
            action
                let response = from_preempt_recv.fifof.first();
                $display("Got response: ", fshow(response));
                if (response.data.body matches tagged Tag_Divider) begin
                    $display("Test 2 PASSED: Got Tag_Divider for empty FIFO");
                end else begin
                    $display("Test 2 FAILED: Expected Tag_Divider but got: ", fshow(response.data.body));
                    $finish(1);
                end
                from_preempt_recv.fifof.deq();
            endaction

            $display("=== ALL TESTS PASSED ===");
            $finish(0);
        endseq
    );
endmodule

