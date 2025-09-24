import Vector::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;

// This version of the AllocationTable is to guard pure, complete DFGs in Bluespec.

typedef UInt#(32) StreamID; // Unique identifier of a stream
typedef UInt#(32) CNodeID;  // Unique identifier of a compute node
typedef UInt#(64) Timestamp_t;

interface AllocationTable#(numeric type number_of_streams, numeric type number_of_resources);
endinterface

typedef struct {
    StreamID sid;
    Timestamp_t timestamp;
} ResourceMapping deriving (Bits, Eq);

module mkFIFOAllocationTable#(
    Vector#(number_of_streams, FIFOF#(Bool)) preempt,
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) deallocate,
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) mark_active,
    Vector#(number_of_streams, FIFOF#(Bool)) allocate,
    Vector#(number_of_streams, FIFOF#(CNodeID)) activate
) (AllocationTable#(number_of_streams, number_of_resources)) 
    provisos (
        Add#(a__, TLog#(number_of_resources), SizeOf#(CNodeID)), 
        Add#(b__, TLog#(number_of_streams), SizeOf#(StreamID)), 
        Add#(1, c__, number_of_resources)
        );

    Reg#(Timestamp_t) cc <- mkReg(0);
    Reg#(Vector#(number_of_resources, Maybe#(StreamID))) resource <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(number_of_resources, Maybe#(Timestamp_t))) timestamp <- mkReg(replicate(tagged Invalid));

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (x.Valid < y.Valid ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid;
    function notEmpty(x) = x.notEmpty;

    rule iter;
        Vector#(number_of_resources, Maybe#(StreamID)) resources_inner = resource;
        Vector#(number_of_resources, Maybe#(Timestamp_t)) timestamp_inner = timestamp;
    
        // Remove all deallocated resources
        for (Int#(32) i = 0; i < fromInteger(valueOf(number_of_streams)); i = i + 1) begin    
            if (deallocate[i] matches tagged Valid .cnodeid) begin 
                resources_inner[cnodeid] = tagged Invalid;
            end 
        end 
        
        let first_allocate = findIndex(notEmpty, allocate);
        if (first_allocate matches tagged Valid .i) begin 
            $display("Handling an allocation");
            allocate[i].deq;
            StreamID sid = extend(i);
            // 1. If there is a free resource, take it 
            let empty = findIndex(findEmpty, resources_inner);
            if (empty matches tagged Valid .idx) begin 
                CNodeID assigned_id = extend(idx);
                resources_inner[idx] = tagged Valid sid;
                timestamp_inner[idx] = tagged Valid cc;
                activate[i].enq(assigned_id);
                $display("No preemping, we've got enough nodes.");
            end else begin // If there is no free resource, take the last allocated one.
                let lru_oldest = fold(findMin, timestamp_inner);
                let idx = findIndex(isEq(lru_oldest), timestamp_inner);
                CNodeID assigned_id = extend(idx.Valid);
                let mapping = resources_inner[idx.Valid].Valid;
                $display("Preempting node %d", mapping);
                preempt[mapping].enq(True);
                resources_inner[idx.Valid] = tagged Valid sid;
                timestamp_inner[idx.Valid] = tagged Valid cc;
                activate[i].enq(assigned_id);
            end
        end 

        resource <= resources_inner;
        timestamp <= timestamp_inner;
    endrule

    rule print_allocation;
        $display("[CC %d] Allocation: ", cc, fshow(resource));
        $display("[CC %d] Times: ", cc, fshow(timestamp));
    endrule 
endmodule 

module mkLRUAllocationTable#(
    Vector#(number_of_streams, FIFOF#(Bool)) preempt,
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) deallocate,
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) mark_active,
    Vector#(number_of_streams, FIFOF#(Bool)) allocate,
    Vector#(number_of_streams, FIFOF#(CNodeID)) activate
) (AllocationTable#(number_of_streams, number_of_resources)) 
    provisos (
        Add#(a__, TLog#(number_of_resources), SizeOf#(CNodeID)), 
        Add#(b__, TLog#(number_of_streams), SizeOf#(StreamID)), 
        Add#(1, c__, number_of_resources)
        );

    Reg#(Timestamp_t) cc <- mkReg(0);
    Reg#(Vector#(number_of_resources, Maybe#(StreamID))) resource <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(number_of_resources, Maybe#(Timestamp_t))) timestamp <- mkReg(replicate(tagged Invalid));

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (x.Valid < y.Valid ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid;
    function notEmpty(x) = x.notEmpty;

    rule iter;
        Vector#(number_of_resources, Maybe#(StreamID)) resources_inner = resource;
        Vector#(number_of_resources, Maybe#(Timestamp_t)) timestamp_inner = timestamp;
    
        // Update all active resources 
        for (Int#(32) i = 0; i < fromInteger(valueOf(number_of_streams)); i = i + 1) begin    
            if (mark_active[i] matches tagged Valid .cnodeid) begin
                timestamp_inner[cnodeid] = tagged Valid cc;
            end

            if (deallocate[i] matches tagged Valid .cnodeid) begin 
                resources_inner[cnodeid] = tagged Invalid;
            end 
        end 
        
        let first_allocate = findIndex(notEmpty, allocate);
        if (first_allocate matches tagged Valid .i) begin 
            $display("Handling an allocation");
            allocate[i].deq;
            StreamID sid = extend(i);
            // 1. If there is a free resource, take it 
            let empty = findIndex(findEmpty, resources_inner);
            if (empty matches tagged Valid .idx) begin 
                CNodeID assigned_id = extend(idx);
                resources_inner[idx] = tagged Valid sid;
                timestamp_inner[idx] = tagged Valid cc;
                activate[i].enq(assigned_id);
                $display("No preemping, we've got enough nodes.");
            end else begin // If there is no free resource, take the last allocated one.
                let lru_oldest = fold(findMin, timestamp_inner);
                let idx = findIndex(isEq(lru_oldest), timestamp_inner);
                CNodeID assigned_id = extend(idx.Valid);
                let mapping = resources_inner[idx.Valid].Valid;
                $display("Preempting node %d", mapping);
                preempt[mapping].enq(True);
                resources_inner[idx.Valid] = tagged Valid sid;
                timestamp_inner[idx.Valid] = tagged Valid cc;
                activate[i].enq(assigned_id);
            end
        end 

        resource <= resources_inner;
        timestamp <= timestamp_inner;
    endrule

    rule print_allocation;
        $display("[CC %d] Allocation: ", cc, fshow(resource));
        $display("[CC %d] Times: ", cc, fshow(timestamp));
    endrule 
endmodule 

// module mkMRUAllocationTable (AllocationTable);
// 
// endmodule 
// 
// module mkRandomAllocationTable (AllocationTable);
// 
// endmodule

module mkGenericWorker#(
    StreamID sid,
    PulseWire preempt,
    Wire#(Bool) deallocate,
    Wire#(Bool) mark_active,
    UInt#(64) start_at_cycle,
    AllocationTable#(number_of_streams, number_of_resources) allocation_table
) (Empty);

    Reg#(UInt#(64)) cc <- mkReg(0);
    Int#(32) num_elements = 20;
    let done <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);

    rule cc_plus;
        cc <= cc + 1;
    endrule

    rule accept_preempt if (allocated && preempt);
        $display("[Cycle %d] Worker %d got preempted", cc, sid);
        allocated <= False;
    endrule

    rule try_allocate if (cc > start_at_cycle && !allocated && done < num_elements);
        $display("[Cycle %d] Worker %d got allocated", cc, sid);
        // let cid <- allocation_table.allocate(sid);
        allocated <= True;
    endrule

    rule compute if (allocated && done < num_elements);
        $display("[Cycle %d] Worker %d is computing element %d/%d", cc, sid, done, num_elements);
        done <= done + 1;
        mark_active <= True;
        if ((done + 1) == num_elements) begin 
            $display("[Cycle %d] Worker %d is done!", cc, sid);
        end 
    endrule  

    rule send_deallocate if (allocated && done >= num_elements);
        $display("[Cycle %d] Worker %d deallocated itself", cc, sid);
        deallocate <= True;
        allocated <= False;
    endrule
endmodule 

// module mkAllocationTableTest (Empty);
//     Vector#(4, PulseWire) preempt <- replicateM(mkPulseWire);
//     Vector#(4, Wire#(Bool)) deallocate <- replicateM(mkDWire(False));
//     Vector#(4, Wire#(Bool)) mark_active <- replicateM(mkDWire(False));
// 
//     AllocationTable#(4, 2) allocator <- mkLRUAllocationTable(
//         preempt,
//         deallocate,
//         mark_active
//     );
// 
//     let worker_a <- mkGenericWorker(0, preempt[0], deallocate[0], mark_active[0], 5, allocator);
//     let worker_b <- mkGenericWorker(1, preempt[1], deallocate[1], mark_active[1], 10, allocator);
//     let worker_c <- mkGenericWorker(2, preempt[2], deallocate[2], mark_active[2], 15, allocator);
//     let worker_d <- mkGenericWorker(3, preempt[3], deallocate[3], mark_active[3], 20, allocator);
// endmodule

// TODO: Add pseudo-LRU and Distance metrics