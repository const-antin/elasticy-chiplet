import Types::*;
import Parameters::*;
import StmtFSM::*;
import FIFO::*;
import FShow::*;
import Vector::*;

interface Allocator_IFC;
    method ActionValue#(UInt#(32)) get_allocation(UInt#(32) id);
endinterface

typedef 1 NUM_RESOURCES;

module mkAllocator#(
    Vector#(NUM_RESOURCES, Wire#(UInt#(32))) allocation_functions
) (Allocator_IFC);    
    Reg#(Vector#(NUM_RESOURCES, Maybe#(UInt#(32)))) allocation <- mkReg(replicate(tagged Invalid));

    function equal(x, y);
        Bool z = False;
        if (y matches tagged Valid .y_idx) begin 
            z = x == y_idx;
        end 
        return z;
    endfunction 
    
    function findAllocated(Int#(32) x);
        return findIndex(equal(x), allocation);
    endfunction 

    function is_invalid(x);
        Bool z = False;
        if (x matches tagged Invalid) begin 
            z = True;
        end
        return z;
    endfunction 

    function findFree(x) = findIndex(is_invalid, allocation);

    function UInt#(TLog#(NUM_RESOURCES)) find_to_preempt(x) = tagged Valid 0; // TODO: Find a more sophisticated solution.

    method ActionValue#(UInt#(32)) get_allocation(UInt#(32) id);
        UInt#(32) allocated;
        if (findAllocated(id) matches tagged Valid .x) begin 
            allocated = extend(x);
            $display("Already allocated: %d to %d", id, x);
        end else if (findFree(id) matches tagged Valid .x) begin 
            allocated = extend(x);
            allocation[x] <= tagged Valid id;
            $display("Free slot allocated: %d to %d", id, x);
        end else if (find_to_preempt(id) matches tagged Valid .x) begin 
            allocation_functions[x] <= id;// (id);
            allocated = x;
            allocation[x] <= tagged Valid id;
            $display("Allocation through preemption: %d to %d", id, x);
        end 
        return allocated;
    endmethod
endmodule 

module mkAllocatorTest (Empty);
    Wire#(UInt#(32)) allocate <- mkWire;
    
    let allocator <- mkAllocator(cons(allocate, nil));

    mkAutoFSM (seq 
        action let x <- allocator.get_allocation(0); endaction 
        action let x <- allocator.get_allocation(1); endaction 
        action let x <- allocator.get_allocation(2); endaction 
    endseq);

    rule p_wire;
        $display("Allocate ", allocate);
    endrule 
endmodule

typedef struct {
    Bit#(1) data;
    UInt#(32) id;
} TaggedData deriving (Eq, FShow, Bits);

module mkPreemptionFSM (Empty);
    let in <- mkFIFO();
    let out <- mkFIFO();
    let topreempt <- mkFIFO();
    let binarymap <- mkBinaryMap(in, out, topreempt);

    mkAutoFSM (
        par
            seq
                action 
                    binarymap.allocate(0);
                endaction 
                action 
                    in.enq(TaggedData {data: 0, id: 0});
                endaction 
                action 
                    binarymap.allocate(1);
                    in.enq(TaggedData {data: 0, id: 0});
                endaction 
                action 
                    in.enq(TaggedData {data: 0, id: 1});
                endaction 
                
            endseq 
            while (True)
                action 
                    $display("Output: ", fshow(out.first));
                    out.deq;
                endaction 
        endpar 
    );
endmodule 

interface BinaryMap_IFC;
    method Action allocate(UInt#(32) id);
endinterface

module mkBinaryMap#(
    FIFO#(TaggedData) in,
    FIFO#(TaggedData) out,
    FIFO#(TaggedData) topreempt
) (BinaryMap_IFC);
    Reg#(Maybe#(UInt#(32))) my_id <- mkReg(tagged Invalid);

    rule compute if (my_id matches tagged Valid .id &&& in.first.id == id);
        out.enq(in.first);
        in.deq;
    endrule 

    rule topreempt if (my_id matches tagged Valid .id &&& in.first.id != id);
        topreempt.enq(in.first);
        in.deq;
    endrule 

    method Action allocate(UInt#(32) id);
        my_id <= tagged Valid id;
        if (my_id matches tagged Valid .v) begin 
            // preempt.save_state(v);
        end 
    endmethod
endmodule 

