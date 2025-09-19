import Vector::*;
import StmtFSM::*;

// This version of the AllocationTable is to guard pure, complete DFGs in Bluespec.

typedef Int#(32) StreamID;

interface AllocationTable#(numeric type number_of_streams, numeric type number_of_resources);
    method Action allocate(Int#(32) userId);
endinterface

typedef struct {
    StreamID sid;
    UInt#(64) timestamp;
} ResourceMapping deriving (Bits, Eq);

module mkFIFOAllocationTable#(
    Vector#(number_of_streams, PulseWire) preempt,
    Vector#(number_of_streams, PulseWire) deallocate,
    Vector#(number_of_streams, PulseWire) mark_active,
    Integer number_of_resources
) (AllocationTable#(number_of_streams, number_of_resources)) provisos (Add#(1, a__, number_of_resources));

    Reg#(UInt#(64)) cc <- mkReg(0);
    Reg#(Vector#(number_of_resources, Maybe#(ResourceMapping))) resource_mapping <- mkReg(replicate(tagged Invalid));
    PulseWire written <- mkPulseWire;

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (x.Valid.timestamp < y.Valid.timestamp ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid.sid;

    for (Int#(32) i = 0; i < fromInteger(number_of_resources); i = i + 1) begin
        rule read_deallocate if (deallocate[i]);
            let idx = findIndex(isMappedTo(i), resource_mapping);
            if (idx matches tagged Valid .i) begin 
                resource_mapping[i] <= tagged Invalid;
            end else begin 
                $display("Received deallocate from something thats not allocated");
            end 
        endrule 
    end 

    method Action allocate(Int#(32) userId);
        // 1. If there is a free resource, take it 
        let empty = findIndex(findEmpty, resource_mapping);
        if (empty matches tagged Valid .idx) begin 
            resource_mapping[idx] <= tagged Valid ResourceMapping {sid: userId, timestamp: cc};
        end else begin // If there is no free resource, take the last allocated one.
            let fifo_oldest = fold(findMin, resource_mapping);
            let index = findIndex(isEq(fifo_oldest), resource_mapping);
            let mapping = resource_mapping[index.Valid].Valid.sid;
            preempt[mapping].send();
            resource_mapping[index.Valid] <= tagged Valid ResourceMapping {sid: userId, timestamp: cc};
        end 
    endmethod
endmodule 

module mkLRUAllocationTable#(
    Vector#(number_of_streams, PulseWire) preempt,
    Vector#(number_of_streams, PulseWire) deallocate,
    Vector#(number_of_streams, PulseWire) mark_active,
    Integer number_of_resources
) (AllocationTable#(number_of_streams, number_of_resources)) provisos (Add#(1, a__, number_of_resources));

    Reg#(UInt#(64)) cc <- mkReg(0);
    Reg#(Vector#(number_of_resources, Maybe#(StreamID))) resource <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(number_of_resources, Maybe#(UInt#(64)))) timestamp <- mkReg(replicate(tagged Invalid));
    PulseWire written <- mkPulseWire;

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (x.Valid < y.Valid ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid;

    for (Int#(32) i = 0; i < fromInteger(number_of_resources); i = i + 1) begin
        rule read_deallocate if (deallocate[i]);
            let idx = findIndex(isMappedTo(i), resource);
            if (idx matches tagged Valid .i) begin 
                resource[i] <= tagged Invalid;
            end else begin 
                $display("Received deallocate from something thats not allocated");
            end 
        endrule 
    end 

    for (Int#(32) i = 0; i < fromInteger(number_of_resources); i = i + 1) begin
        rule read_active if (mark_active[i]);
            $display("Got active signal from resource %d.", i);
            let idx = findIndex(isMappedTo(i), resource);
            if (idx matches tagged Valid .i) begin 
                timestamp[i] <= tagged Valid cc;
            end else begin 
                $display("Received deallocate from something thats not allocated");
            end 
        endrule 
    end 

    // Issue: This does not fire because of the read_active thing.
    method Action allocate(Int#(32) userId);
        // 1. If there is a free resource, take it 
        let empty = findIndex(findEmpty, resource);
        if (empty matches tagged Valid .idx) begin 
            resource[idx] <= tagged Valid userId;
        end else begin // If there is no free resource, take the last allocated one.
            let lru_oldest = fold(findMin, timestamp);
            let index = findIndex(isEq(lru_oldest), timestamp);
            let mapping = resource[index.Valid].Valid;
            preempt[mapping].send();
            resource[index.Valid] <= tagged Valid userId;
            timestamp[index.Valid] <= tagged Valid cc;
        end 
    endmethod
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
    PulseWire deallocate,
    PulseWire mark_active,
    AllocationTable#(number_of_streams, number_of_resources) allocation_table
) (Empty);

    Reg#(UInt#(64)) cc <- mkReg(0);
    Int#(32) num_elements = 8;
    let done <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);

    rule cc_plus;
        cc <= cc + 1;
    endrule

    rule accept_preempt if (allocated && preempt);
        $display("[Cycle %d] Worker %d got preempted", cc, sid);
        allocated <= False;
    endrule

    rule try_allocate if (!allocated && done < 8);
        $display("[Cycle %d] Worker %d got allocated", cc, sid);
        allocation_table.allocate(sid);
        allocated <= True;
    endrule

    rule compute if (allocated && done < 8);
        // $display("Worker %d is computing element %d/512", sid, done);
        done <= done + 1;
        mark_active.send();
        if ((done + 1) == num_elements) begin 
            $display("[Cycle %d] Worker %d is done!", cc, sid);
        end 
    endrule  

    rule send_deallocate if (allocated && done >= 8);
        $display("[Cycle %d] Worker %d deallocated itself", cc, sid);
        deallocate.send();
        allocated <= False;
    endrule
endmodule 

module mkAllocationTableTest (Empty);
    Vector#(3, PulseWire) preempt <- replicateM(mkPulseWire);
    Vector#(3, PulseWire) deallocate <- replicateM(mkPulseWire);
    Vector#(3, PulseWire) mark_active <- replicateM(mkPulseWire);

    AllocationTable#(3, 2) allocator <- mkLRUAllocationTable(
        preempt,
        deallocate,
        mark_active,
        2
    );

    let worker_a <- mkGenericWorker(0, preempt[0], deallocate[0], mark_active[0], allocator);
    let worker_b <- mkGenericWorker(1, preempt[1], deallocate[1], mark_active[1], allocator);
    let worker_c <- mkGenericWorker(2, preempt[2], deallocate[2], mark_active[2], allocator);
endmodule