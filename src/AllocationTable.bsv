import Vector::*;
import StmtFSM::*;

// This version of the AllocationTable is to guard pure, complete DFGs in Bluespec.

typedef Int#(32) StreamID; // Unique identifier of a stream
typedef Int#(32) CNodeID;  // Unique identifier of a compute node
typedef UInt#(64) Timestamp_t;

interface AllocationTable#(numeric type number_of_streams, numeric type number_of_resources);
    method ActionValue#(CNodeID) allocate(StreamID sid);
endinterface

typedef struct {
    StreamID sid;
    Timestamp_t timestamp;
} ResourceMapping deriving (Bits, Eq);

module mkFIFOAllocationTable#(
    Vector#(number_of_streams, PulseWire) preempt,
    Vector#(number_of_streams, PulseWire) deallocate,
    Vector#(number_of_streams, PulseWire) mark_active,
    Integer number_of_resources
) (AllocationTable#(number_of_streams, number_of_resources)) provisos (Add#(1, a__, number_of_resources), Add#(b__, TAdd#(1, TLog#(number_of_resources)), SizeOf#(CNodeID)), Add#(c__, TLog#(number_of_resources), SizeOf#(CNodeID)));

    Reg#(Timestamp_t) cc <- mkReg(0);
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

    method ActionValue#(CNodeID) allocate(StreamID sid);
        CNodeID ret;
        // 1. If there is a free resource, take it 
        let empty = findIndex(findEmpty, resource_mapping);
        if (empty matches tagged Valid .idx) begin 
            resource_mapping[idx] <= tagged Valid ResourceMapping {sid: sid, timestamp: cc};
            ret = unpack(extend(pack((idx))));
        end else begin // If there is no free resource, take the last allocated one.
            let fifo_oldest = fold(findMin, resource_mapping);
            let idx = findIndex(isEq(fifo_oldest), resource_mapping);
            let mapping = resource_mapping[idx.Valid].Valid.sid;
            preempt[mapping].send();
            resource_mapping[idx.Valid] <= tagged Valid ResourceMapping {sid: sid, timestamp: cc};
            ret = unpack(extend(pack((idx.Valid))));
        end
        return ret;
    endmethod
endmodule 

module mkLRUAllocationTable#(
    Vector#(number_of_streams, PulseWire) preempt,
    Vector#(number_of_streams, PulseWire) deallocate,
    Vector#(number_of_streams, PulseWire) mark_active,
    Integer number_of_streams,
    Integer number_of_resources
) (AllocationTable#(number_of_streams, number_of_resources)) provisos (Add#(1, a__, number_of_resources), Add#(b__, TAdd#(1, TLog#(number_of_resources)), SizeOf#(CNodeID)), Add#(c__, TLog#(number_of_resources), SizeOf#(CNodeID)));

    Reg#(Timestamp_t) cc <- mkReg(0);
    Reg#(Vector#(number_of_resources, Maybe#(StreamID))) resource[2] <- mkCReg(2, replicate(tagged Invalid));
    Reg#(Vector#(number_of_resources, Maybe#(Timestamp_t))) timestamp[2] <- mkCReg(2, replicate(tagged Invalid));
    PulseWire written <- mkPulseWire;

    Wire#(UInt#(TLog#(number_of_resources))) change_idx <- mkWire;
    Wire#(StreamID) change_stream <- mkWire;
    Wire#(Timestamp_t) change_timestamp <- mkWire;

    rule ccplus;
        cc <= cc + 1;
    endrule 

    function findEmpty(x) = !isValid(x);
    function findMin(x, y) = (x.Valid < y.Valid ? x : y);
    function isEq(x, y) = x == y;
    function isMappedTo(stream, r_mapping) = isValid(r_mapping) &&& stream == r_mapping.Valid;

    for (Int#(32) i = 0; i < fromInteger(number_of_resources); i = i + 1) begin
        rule read_deallocate if (deallocate[i]);
            let idx = findIndex(isMappedTo(i), resource[0]);
            if (idx matches tagged Valid .i) begin 
                resource[0][i] <= tagged Invalid;
            end else begin 
                $display("Received deallocate from something thats not allocated");
            end 
        endrule 
    end 

    for (Int#(32) i = 0; i < fromInteger(number_of_streams); i = i + 1) begin
        rule read_active if (mark_active[i]);
            $display("Got active signal from resource %d.", i);
            let idx = findIndex(isMappedTo(i), resource[0]);
            if (idx matches tagged Valid .i) begin 
                timestamp[0][i] <= tagged Valid cc;
            end else begin 
                $display("Received deallocate from something thats not allocated");
            end 
        endrule 
    end 

    // Issue: This does not fire because of the read_active thing.
    method ActionValue#(CNodeID) allocate(StreamID sid);
        CNodeID ret;
        // 1. If there is a free resource, take it 
        let empty = findIndex(findEmpty, resource[1]);
        if (empty matches tagged Valid .idx) begin 
            change_idx <= idx;
            change_stream <= sid;
            resource[1][idx] <= tagged Valid sid;
            ret = unpack(extend(pack(idx)));
        end else begin // If there is no free resource, take the last allocated one.
            let lru_oldest = fold(findMin, timestamp[1]);
            let idx = findIndex(isEq(lru_oldest), timestamp[1]);
            let mapping = resource[1][idx.Valid].Valid;
            preempt[mapping].send();
            resource[1][idx.Valid] <= tagged Valid sid;
            timestamp[1][idx.Valid] <= tagged Valid cc;
            ret = unpack(extend(pack(idx)));
        end 
        return ret;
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
        let cid <- allocation_table.allocate(sid);
        allocated <= True;
    endrule

    rule compute if (allocated && done < num_elements);
        $display("[Cycle %d] Worker %d is computing element %d/%d", cc, sid, done, num_elements);
        done <= done + 1;
        mark_active.send();
        if ((done + 1) == num_elements) begin 
            $display("[Cycle %d] Worker %d is done!", cc, sid);
        end 
    endrule  

    rule send_deallocate if (allocated && done >= num_elements);
        $display("[Cycle %d] Worker %d deallocated itself", cc, sid);
        deallocate.send();
        allocated <= False;
    endrule
endmodule 

module mkAllocationTableTest (Empty);
    Vector#(4, PulseWire) preempt <- replicateM(mkPulseWire);
    Vector#(4, PulseWire) deallocate <- replicateM(mkPulseWire);
    Vector#(4, PulseWire) mark_active <- replicateM(mkPulseWire);

    AllocationTable#(4, 2) allocator <- mkLRUAllocationTable(
        preempt,
        deallocate,
        mark_active,
        4,
        2
    );

    let worker_a <- mkGenericWorker(0, preempt[0], deallocate[0], mark_active[0], 5, allocator);
    let worker_b <- mkGenericWorker(1, preempt[1], deallocate[1], mark_active[1], 10, allocator);
    let worker_c <- mkGenericWorker(2, preempt[2], deallocate[2], mark_active[2], 15, allocator);
    let worker_d <- mkGenericWorker(3, preempt[3], deallocate[3], mark_active[3], 20, allocator);
endmodule

// TODO: Add pseudo-LRU and Distance metrics