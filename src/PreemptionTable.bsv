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

interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_ports
    );

    interface RecvCommit#(Tuple2#(UInt#(TLog#(num_ports)), GlobalPortID)) preempt_request;
    interface SendCommit#(Tuple2#(UInt#(TLog#(num_ports)), ChannelMessage)) from_preempt;
    interface RecvCommit#(Tuple2#(UInt#(TLog#(num_ports)), ChannelMessage)) into_preempt;
    method Bool is_initialized();
endinterface

module mkPreemptionTable#(
    function UInt#(TLog#(num_entries)) idToStorageLocation(GlobalPortID x)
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

    RecvCommitToFIFOF#(Tuple2#(UInt#(TLog#(num_ports)), GlobalPortID)) preempt_request_recv <- mkRecvCommitToFIFOF;
    FIFOFToSendCommit#(Tuple2#(UInt#(TLog#(num_ports)), ChannelMessage)) from_preempt_send <- mkFIFOFToSendCommit;
    RecvCommitToFIFOF#(Tuple2#(UInt#(TLog#(num_ports)), ChannelMessage)) into_preempt_recv <- mkRecvCommitToFIFOF;

    // Use RegFileOfFIFOs for storage
    RegFileOfFIFOs#(num_entries, depth, ChannelMessage) storage <- mkRegFileOfFIFOs();

    // Track which FIFO each port should read from
    Reg#(Vector#(num_ports, Maybe#(GlobalPortID))) active_read <- mkReg(replicate(tagged Invalid));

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
        end else begin
            init_idx <= init_idx + 1;
        end
    endrule

    rule handle_input if (initialized); 
        let {p, in} = into_preempt_recv.fifof.first();
        let loc = idToStorageLocation(in.id);
        if (storage.notFull(loc)) begin
            storage.enq(loc, in);
            into_preempt_recv.fifof.deq();
            $display("[CC: %d] PreemptionTable: Stored message to FIFO %d for port %d, msg: %s", cc, loc, p, fshow(in));
        end else begin 
            $display("[CC: %d] PreemptionTable: Storage full for port %d", cc, p);
        end 
    endrule

    // (* preempts = "handle_input, handle_request" *)
    // (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_request if (initialized); 
        let {p, req} = preempt_request_recv.fifof.first();
        $display("[CC: %d] PreemptionTable: Handling request from port %d for %s", cc, p, fshow(req));
        preempt_request_recv.fifof.deq();
        let new_active_read = active_read;
        new_active_read[p] = tagged Valid req;
        active_read <= new_active_read;
    endrule 

    function entry_is_active_and_nonempty(x) = isValid(x) &&& storage.notEmpty(idToStorageLocation(x.Valid));
    function find_active_and_nonempty_read(x) = findIndex(entry_is_active_and_nonempty, x);

    // (* preempts = "handle_output, handle_input" *)
    (* preempts = "handle_request, (handle_input, handle_output)" *)
    rule handle_output if (initialized &&& find_active_and_nonempty_read(active_read) matches tagged Valid .i);
        let read_from = active_read[i].Valid;
        let loc = idToStorageLocation(read_from);
        let next = storage.first(loc);
        storage.deq(loc);
        from_preempt_send.fifof.enq(tuple2(i, next));
        $display("[CC: %d] PreemptionTable: Port %0d: Sent message from FIFO %0d, Message: %s", cc, i, loc, fshow(next));
    endrule

    method Bool is_initialized();
        return initialized;
    endmethod

    interface RecvCommit preempt_request = preempt_request_recv.recv;
    interface SendCommit from_preempt = from_preempt_send.send;
    interface RecvCommit into_preempt = into_preempt_recv.recv;
endmodule 

typedef 512 PREEMPTION_TABLE_TEST_SIZE;
typedef 2 PREEMPTION_TABLE_TEST_NUM_PORTS;
typedef 2 PREEMPTION_TABLE_TEST_DEPTH;

// module mkPreemptionTableTest();
//     Vector#(PREEMPTION_TABLE_TEST_NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF);
//     Vector#(PREEMPTION_TABLE_TEST_NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF);
//     Vector#(PREEMPTION_TABLE_TEST_NUM_PORTS, FIFOF#(GlobalPortID)) preempt_request <- replicateM(mkFIFOF);
// 
//     let sid_zero = InstructionIdx { id: 0, compute_type: ComputeType_IO };
//     let sid_one = InstructionIdx { id: 1, compute_type: ComputeType_IO };
// 
//     GlobalPortID sid0pid0 = GlobalPortID {sid: sid_zero, pid: 0};
//     GlobalPortID sid1pid0 = GlobalPortID {sid: sid_one, pid: 0};
//     ChannelMessage cmsg = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0), id: GlobalPortID {sid: sid_zero, pid: 0}, ctr: 0};
//     ChannelMessage cmsg2 = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0), id: GlobalPortID {sid: sid_one, pid: 0}, ctr: 0};
// 
//     function UInt#(TLog#(PREEMPTION_TABLE_TEST_SIZE)) idToStorageLocation(GlobalPortID x); 
//         return truncate(x.sid.id * fromInteger(valueOf(PREEMPTION_TABLE_TEST_NUM_PORTS)) + extend(x.pid));
//     endfunction
// 
//     PreemptionTable_IFC#(PREEMPTION_TABLE_TEST_SIZE, PREEMPTION_TABLE_TEST_DEPTH, PREEMPTION_TABLE_TEST_NUM_PORTS) pt <- mkPreemptionTable(
//         into_preempt, map(fifofToFifo, from_preempt), preempt_request, idToStorageLocation
//     );
// 
//     mkAutoFSM (
//         seq 
//             par 
//                 seq 
//                     preempt_request[0].enq(sid0pid0);
//                     into_preempt[0].enq(cmsg);
//                     preempt_request[0].enq(sid0pid0);
//                     action 
//                         if (from_preempt[0].first != cmsg) begin 
//                                 $display("ERROR, got ", fshow(from_preempt[0].first));
//                                 $finish(-1);
//                         end 
//                     endaction 
//                     from_preempt[0].deq();
//                     $display("Received it back");
//                 endseq 
//                 seq 
//                     preempt_request[1].enq(sid1pid0);
//                     into_preempt[1].enq(cmsg2);
//                     preempt_request[1].enq(sid1pid0);
//                     action 
//                         if (from_preempt[1].first != cmsg2) begin 
//                                 $display("ERROR, received ", fshow(from_preempt[0].first));
//                                 $finish(-1);
//                         end 
//                     endaction 
//                     from_preempt[1].deq();
//                     $display("Received it back");
//                 endseq 
//             endpar 
//             $display("SUCCESS");
//         endseq 
//     );
// endmodule