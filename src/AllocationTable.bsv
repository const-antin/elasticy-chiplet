import Vector::*;
import StmtFSM::*;
import FIFOF::*;
import FShow::*;
import DReg::*;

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
    Vector#(number_of_streams, FIFOF#(Bool)) preempt, // Output to be used to temporarily pause a previously allocated machine
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) deallocate, // Input for nodes that are done computing
    Vector#(number_of_streams, Reg#(Maybe#(CNodeID))) mark_active, // Input: Node is currenly getting/sending IO
    Vector#(number_of_streams, FIFOF#(Bool)) allocate, // Input: New node wants to execute
    Vector#(number_of_streams, FIFOF#(CNodeID)) activate // Output: New node may execute
) (AllocationTable#(number_of_streams, number_of_resources)) // Streams: Total number of stream IDs, resources: Number of resources for this compute category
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

    // rule print_allocation;
    //     $display("[CC %d] Allocation: ", cc, fshow(resource));
    //     $display("[CC %d] Times: ", cc, fshow(timestamp));
    // endrule 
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

            $display("[CC %d] Allocation: ", cc, fshow(resources_inner));
        end 

        resource <= resources_inner;
        timestamp <= timestamp_inner;
    endrule

    // rule print_allocation;
    //     $display("[CC %d] Allocation: ", cc, fshow(resource));
    //     $display("[CC %d] Times: ", cc, fshow(timestamp));
    // endrule 
endmodule 

typedef 5 UTILIZATION_ALLOCATION_TABLE_HISTORY_DEPTH;

// This strategy keeps track of the utilization of compute nodes over the last `n` steps, and 
// replaces the one that had the least activity during that time. 
module mkLowestUtilizationAllocationTable#(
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
    Reg#(Vector#(number_of_resources, Maybe#(Bit#(UTILIZATION_ALLOCATION_TABLE_HISTORY_DEPTH)))) timestamp <- mkReg(replicate(tagged Invalid));

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (countOnes(x.Valid) < countOnes(y.Valid) ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid;
    function notEmpty(x) = x.notEmpty;

    rule iter;
        Vector#(number_of_resources, Maybe#(StreamID)) resources_inner = resource;
        Vector#(number_of_resources, Maybe#(Bit#(UTILIZATION_ALLOCATION_TABLE_HISTORY_DEPTH)) timestamp_inner = timestamp;
    
        // Update all active resources 
        for (Int#(32) i = 0; i < fromInteger(valueOf(number_of_streams)); i = i + 1) begin    
            if (mark_active[i] matches tagged Valid .cnodeid) begin
                timestamp_inner[cnodeid] = timestamp_inner[cnodeid] << 1 | 1;
            end else begin 
                timestamp_inner[cnodeid] = timestamp_inner[cnodeid] << 1 | 0;
            end 

            if (deallocate[i] matches tagged Valid .cnodeid) begin 
                resources_inner[cnodeid] = tagged Invalid;
            end 
        end 
        
        let first_allocate = findIndex(notEmpty, allocate);
        if (first_allocate matches tagged Valid .i) begin 
            allocate[i].deq;
            StreamID sid = extend(i);
            // 1. If there is a free resource, take it 
            let empty = findIndex(findEmpty, resources_inner);
            if (empty matches tagged Valid .idx) begin 
                CNodeID assigned_id = extend(idx);
                resources_inner[idx] = tagged Valid sid;
                timestamp_inner[idx] = tagged Valid 1;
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
                timestamp_inner[idx.Valid] = tagged Valid 1;
                activate[i].enq(assigned_id);
            end

            $display("[CC %d] Allocation: ", cc, fshow(resources_inner));
        end 

        resource <= resources_inner;
        timestamp <= timestamp_inner;
    endrule

    // rule print_allocation;
    //     $display("[CC %d] Allocation: ", cc, fshow(resource));
    //     $display("[CC %d] Times: ", cc, fshow(timestamp));
    // endrule 
endmodule 


// module mkMRUAllocationTable (AllocationTable);
// 
// endmodule 
// 
// module mkRandomAllocationTable (AllocationTable);
// 
// endmodule

interface GenericWorker_IFC;
    method Bool is_allocated();
    method Bool is_done();
endinterface 

module mkGenericWorker#(
    StreamID sid,
    FIFOF#(Bool)             preempt,      // pause signal from table
    Reg#(Maybe#(CNodeID))    deallocate,   // worker writes here when done
    Reg#(Maybe#(CNodeID))    mark_active,  // worker marks itself active
    FIFOF#(Bool)             allocate,     // worker requests execution
    FIFOF#(CNodeID)          activate,     // table grants execution
    UInt#(64)                start_at_cycle,
    Int#(32)                num_elements
) (GenericWorker_IFC);

    Reg#(UInt#(64)) cc <- mkReg(0);
    Reg#(Int#(32)) done <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Bool) alloc_requested <- mkReg(False);
    Reg#(CNodeID) nodeid <- mkReg(0);

    // ------------------------------------------------------------
    // Cycle counter
    // ------------------------------------------------------------
    rule cc_plus;
        cc <= cc + 1;
    endrule

    // ------------------------------------------------------------
    // Preemption handler
    // ------------------------------------------------------------
    rule accept_preempt if (allocated && preempt.notEmpty);
        $display("Got deallocation for sid %d", sid);
        preempt.deq;
        $display("[Cycle %d] Worker %02d got preempted", cc, sid);
        allocated <= False;
    endrule

    // ------------------------------------------------------------
    // Try allocate
    // ------------------------------------------------------------
    rule req_allocate if (cc > start_at_cycle && !allocated && done < num_elements && !alloc_requested);
        allocate.enq(True);
        $display("[Cycle %d] Worker %02d trying allocate", cc, sid);
        alloc_requested <= True;
    endrule

    rule ack_allocate if (alloc_requested &&& !preempt.notEmpty);
        $display("Got allocation for sid %d", sid);
        activate.deq;
        nodeid <= activate.first;
        alloc_requested <= False;
        allocated <= True;
    endrule

    rule abort if (alloc_requested &&& preempt.notEmpty);
        $display("Got allocation for sid %d, but aborting it", sid);
        activate.deq;
        preempt.deq;
        alloc_requested <= False;
        allocated <= False;
    endrule

    // ------------------------------------------------------------
    // Compute loop
    // ------------------------------------------------------------
    rule compute if (allocated && done < num_elements);
        $display("[Cycle %d] Worker %02d is computing element %02d/%02d", cc, sid, done, num_elements);
        done <= done + 1;
        mark_active <= tagged Valid nodeid; // mark node active
        if ((done + 1) == num_elements) begin
            $display("[Cycle %d] Worker %02d is done!", cc, sid);
        end
    endrule  

    // ------------------------------------------------------------
    // Deallocate when finished
    // ------------------------------------------------------------
    rule send_deallocate if (allocated && done >= num_elements);
        $display("[Cycle %d] Worker %d deallocated itself", cc, sid);
        deallocate <= tagged Valid nodeid;
        allocated <= False;
    endrule

    method Bool is_allocated();
        return allocated && !preempt.notEmpty;
    endmethod 

    method Bool is_done();
        return done >= num_elements;
    endmethod 
endmodule

typedef 2 ALLOCATION_TABLE_TEST_OCCUPANCY;

module mkAllocationTableTest (Empty);
    // === Interfaces ===
    Vector#(4, FIFOF#(Bool))       preempt     <- replicateM(mkFIFOF);
    Vector#(4, Reg#(Maybe#(CNodeID))) deallocate  <- replicateM(mkReg(tagged Invalid));
    Vector#(4, Reg#(Maybe#(CNodeID))) mark_active <- replicateM(mkDReg(tagged Invalid));
    Vector#(4, FIFOF#(Bool))       allocate    <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(CNodeID))    activate    <- replicateM(mkFIFOF);
    Reg#(UInt#(64)) cc <- mkReg(0);

    // === Allocation table ===
    AllocationTable#(4, ALLOCATION_TABLE_TEST_OCCUPANCY) allocator <- mkLRUAllocationTable(
        preempt,
        deallocate,
        mark_active,
        allocate,
        activate
    );

    // === Workers ===
    let num_elements = 50;
    let worker_a <- mkGenericWorker(0, preempt[0], deallocate[0], mark_active[0], allocate[0], activate[0], 5,  num_elements);
    let worker_b <- mkGenericWorker(1, preempt[1], deallocate[1], mark_active[1], allocate[1], activate[1], 10, num_elements);
    let worker_c <- mkGenericWorker(2, preempt[2], deallocate[2], mark_active[2], allocate[2], activate[2], 15, num_elements);
    let worker_d <- mkGenericWorker(3, preempt[3], deallocate[3], mark_active[3], allocate[3], activate[3], 20, num_elements);

    function is_allocated(x) = x.is_allocated();

    rule print_allocation;
        let allocation = map(is_allocated, cons(worker_a, cons(worker_b, (cons(worker_c, (cons(worker_d, nil)))))));
        Bit#(4) any = unpack(pack(allocation));
        let ones = countOnes(any);
        if (ones > 2) begin 
            $display("Error: More than two workers thought they're allocated at the same time");
            $finish(-1);
        end 
    endrule

    function is_done(x) = x.is_done();

    rule ccplus;
        cc <= cc + 1;
    endrule 

    rule fin; 
        let allocation = map(is_done, cons(worker_a, cons(worker_b, (cons(worker_c, (cons(worker_d, nil)))))));
        Bit#(4) any = unpack(pack(allocation));
        let ones = countOnes(any);
        if (ones >= 4) begin 
            $display("SUCCESS. TOTAL UTILIZATION: %03d/%03d", num_elements*4, (cc-1)*fromInteger(valueOf(ALLOCATION_TABLE_TEST_OCCUPANCY)));
            $finish(0);
        end 
    endrule 

endmodule

// TODO: Add pseudo-LRU and Distance metrics