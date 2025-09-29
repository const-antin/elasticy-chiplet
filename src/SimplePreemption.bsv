import Types::*;
import Parameters::*;
import StmtFSM::*;
import FIFO::*;
import FShow::*;
import Vector::*;

interface Allocator_IFC;
    method Action get_allocation(UInt#(32) id);
endinterface

typedef 1 NUM_RESOURCES;

module mkAllocator#(
    Vector#(NUM_RESOURCES, function Action allocate(UInt#(32) id)) allocation_functions
) (Allocator_IFC);    
    Reg#(Vector#(NUM_RESOURCES, Maybe#(UInt#(32)))) allocation <- mkReg(replicate(tagged Invalid));

    function equal(x, y);
        Bool z = False;
        if (y matches tagged Valid .y_idx) begin 
            z = x == y_idx;
        end 
        return z;
    endfunction 
    
    function findAllocated(x) = findIndex(x, allocation);

    function is_invalid(x);
        Bool z = False;
        if (x matches tagged Invalid) begin 
            z = True;
        end
        return z;
    endfunction 

    function findFree(x) = findIndex(is_invalid, allocation);

    function find_to_preempt(x) = 0; // TODO: Find a more sophisticated solution.

    method Action get_allocation(UInt#(32) id);
        UInt#(32) allocated;
        if (findAllocated(id) matches tagged Valid .x) begin 
            allocated = x;
        end else if (allocateFree(id) matches tagged Valid .x) begin 
            allocated = x;
            allocation[x] <= tagged Valid id;
        end else if (findToPreempt(id) matches tagged Valid .x) begin 
            allocate_functions[x].allocate(id);
            allocated = x;
            allocation[x] <= tagged Valid id;
        end 
    endmethod
endmodule 

module mkAllocatorTest (Empty);
    function allocate(x) = $display("Allocate ", x);
    Vector#(NUM_RESOURCES, function Action allocate(Int#(32) id)) allocates <- replicate(allocate);

    let allocator <- mkAllocator(allocates);

    mkAutoFSM (seq 
        action get_allocation(0); endaction 
        action get_allocation(1); endaction 
        action get_allocation(2); endaction 
    endseq);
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

