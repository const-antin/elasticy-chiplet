import Vector::*;
import FIFO::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Operation::*;
import RandomLoad::*;
import AllocationTable::*;
import DReg::*;
import FShow::*;

interface AllocationWrapper_IFC#(numeric type num_inputs, numeric type num_outputs);
endinterface 

module mkAllocationWrapper#( 
    StreamID sid,
    FIFOF#(Bool) preempt, 
    Reg#(Maybe#(CNodeID)) deallocate, 
    Reg#(Maybe#(CNodeID)) mark_active,
    FIFOF#(Bool) allocate,
    FIFOF#(CNodeID) activate,
    Bool any, // Normally, the wrapper allocates the module when all inputs are ready.
              // This requires all inputs to have the same data rate (e.g. Map). With `any`, 
              // it gets allocated when just one input is ready.
    Vector#(num_inputs, FIFOF#(ChannelMessage)) input_in, 
    Vector#(num_inputs, FIFOF#(ChannelMessage)) input_out, 
    Vector#(num_outputs, FIFOF#(ChannelMessage)) output_in, 
    Vector#(num_outputs, FIFOF#(ChannelMessage)) output_out
    ) (AllocationWrapper_IFC#(num_inputs, num_outputs));

    Reg#(UInt#(64)) cc <- mkReg(0);

    Reg#(Bool) mark_active_reg <- mkDReg(False);
    PulseWire active <- mkPulseWireOR;

    function notEmpty(x) = x.notEmpty;
    function notFull(x) = x.notFull;
    function input_ready = (((any &&& unpack(reduceOr(pack(map(notEmpty, input_in))))) || unpack(reduceAnd(pack(map(notEmpty, input_in))))) && valueOf(num_inputs) > 0);
    function any_output_ready = unpack(pack(reduceOr(pack(map(notEmpty, output_in)))));
    function not_blocked = unpack(pack(reduceAnd(pack(map(notFull, output_out)))));

    Reg#(Bool) sent_allocate <- mkReg(False);
    Reg#(Maybe#(CNodeID)) allocated <- mkReg(tagged Invalid);
    Vector#(num_outputs, Reg#(Bool)) end_received <- replicateM(mkReg(False));

    function Bool read(Reg#(Bool) x) = x._read;

    function has_ended;
        Vector#(num_outputs, Bool) x = map(read, end_received);
        Bit#(num_outputs) er = pack(x);
        Bit#(1) r = reduceAnd(er);
        return r == 1;
    endfunction 

    Wire#(Bool) toallocate <- mkWire;

    rule allocate_rule if (!sent_allocate &&& allocated matches tagged Invalid &&& (input_ready || any_output_ready) &&& (not_blocked || valueOf(num_outputs) == 0));
        toallocate <= True;
        sent_allocate <= True;
    endrule

    (* preempts = "mm, mm2" *)
    rule mm if (toallocate);
        // $display("sent request to allocate %d", sid);
        allocate.enq(True);
    endrule

    rule mm2 if (toallocate);
        // $display("Error in allocation.");
        $finish(-1);
    endrule 

    rule deallocate_rule if (isValid(allocated) && has_ended);
    if (valueOf(num_outputs) > 0 && has_ended) begin
        $display("[Cycle %d, Node %d] Deallocating", cc, sid);
        deallocate <= tagged Valid allocated.Valid;
        allocated <= tagged Invalid;
    end
    endrule

    rule preemption_rule if (isValid(allocated) && preempt.notEmpty);
        $display("[Cycle %d, Node %d] Preempting", cc, sid);
        allocated <= tagged Invalid;
        preempt.deq;
    endrule

    rule receive_allocate if (sent_allocate && !preempt.notEmpty);
        $display("[Cycle %d, Node %d] Allocating", cc, sid);
        activate.deq;
        allocated <= tagged Valid activate.first;
        sent_allocate <= False;
    endrule

    rule preempt_allocate if (sent_allocate && preempt.notEmpty);
        $display("[Cycle %d, Node %d] Allocate accepted, but preempted", cc, sid);
        activate.deq;
        preempt.deq;
        sent_allocate <= False;
    endrule 

    for (Int#(32) i = 0; i < fromInteger(valueOf(num_inputs)); i = i + 1) begin 
        rule pass_input if (isValid(allocated));
            let got = input_in[i].first;
            input_in[i].deq;
            $display("[CC: %d, Node %d] Passing input", cc, sid);
            input_out[i].enq(got);
            active.send();
        endrule 
    end 

    for (Int#(32) i = 0; i < fromInteger(valueOf(num_outputs)); i = i + 1) begin 
        rule pass_output if (isValid(allocated));
            let got = output_in[i].first;
            output_in[i].deq;
            $display("[CC: %d, Node %d] Passing output", cc, sid);
            output_out[i].enq(got);
            if (got matches tagged Tag_EndToken) begin 
                // end_received[i] <= True;
            end else begin 
                active.send();
            end 
        endrule 
    end 

    rule active_wire_to_reg;
        if (active) begin 
            mark_active <= allocated;
        end 
    endrule

    rule ccplus;
        cc <= cc + 1;
    endrule 
endmodule 

module mkAllocationWrapperTest (Empty);
    Vector#(6, FIFOF#(ChannelMessage)) fifos_true <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(ChannelMessage)) fifos_wrap <- replicateM(mkFIFOF);

    Empty mod_0 <- mkRandomOffChipLoad(0, Cons(32, Cons(1, Cons(2, Cons(4, Nil)))),nil, cons(toPut(fifos_true[0]), nil));
    Empty mod_1 <- mkRandomOffChipLoad(1, Cons(32, Cons(1, Cons(2, Cons(4, Nil)))),nil, cons(toPut(fifos_true[1]), nil));

    Empty mod_2 <- mkBinaryMap(2, matmul_t_tile, cons(fifoToGetS(fifofToFifo(fifos_true[2])), cons(fifoToGetS(fifofToFifo(fifos_true[3])), nil)), cons(toPut(fifos_true[4]), nil));
    Empty mod_3 <- mkPrinter(3, "Output", cons(fifoToGetS(fifofToFifo(fifos_true[5])), nil), nil);

    Vector#(4, FIFOF#(Bool)) preempt <- replicateM(mkFIFOF);
    Vector#(4, Reg#(Maybe#(CNodeID))) deallocate <- replicateM(mkReg(tagged Invalid));
    Vector#(4, Reg#(Maybe#(CNodeID))) mark_active <- replicateM(mkDReg(tagged Invalid));
    Vector#(4, FIFOF#(Bool)) allocate <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(CNodeID)) activate <- replicateM(mkFIFOF);

    AllocationTable#(4, 4) allocator <- mkLRUAllocationTable(
        preempt,
        deallocate,
        mark_active,
        allocate,
        activate
    );
    AllocationWrapper_IFC#(0, 1) wrap_mod_0 <- mkAllocationWrapper (0,
        preempt[0],
        deallocate[0], 
        mark_active[0],
        allocate[0],
        activate[0],
        False, 
        nil, 
        nil, 
        cons(fifos_true[0], nil), 
        cons(fifos_wrap[0], nil)
    );
    AllocationWrapper_IFC#(0, 1) wrap_mod_1 <- mkAllocationWrapper (1,
        preempt[1],
        deallocate[1], 
        mark_active[1],
        allocate[1],
        activate[1],
        False, 
        nil, 
        nil, 
        cons(fifos_true[1], nil), 
        cons(fifos_wrap[1], nil)
    );
    AllocationWrapper_IFC#(2, 1) wrap_mod_2 <- mkAllocationWrapper (2,
        preempt[2],
        deallocate[2], 
        mark_active[2],
        allocate[2],
        activate[2],
        False, 
        cons(fifos_wrap[0], cons(fifos_wrap[1], nil)), 
        cons(fifos_true[2], cons(fifos_true[3], nil)), 
        cons(fifos_true[4], nil), 
        cons(fifos_wrap[2], nil)
    );
    AllocationWrapper_IFC#(1, 0) wrap_mod_3 <- mkAllocationWrapper (3,
        preempt[3],
        deallocate[3], 
        mark_active[3],
        allocate[3],
        activate[3],
        False,
        cons(fifos_wrap[2], nil), 
        cons(fifos_true[5], nil),
        nil, 
        nil
    );
endmodule

module mkReference (Empty);
    // Direct connection FIFOs between modules
    Vector#(3, FIFOF#(ChannelMessage)) direct_fifos <- replicateM(mkFIFOF);

    // Module instances with direct connections
    Empty mod_0 <- mkRandomOffChipLoad(0, Cons(32, Cons(1, Cons(2, Cons(4, Nil)))), 
                                       nil, 
                                       cons(toPut(direct_fifos[0]), nil));
                                       
    Empty mod_1 <- mkRandomOffChipLoad(1, Cons(32, Cons(1, Cons(2, Cons(4, Nil)))), 
                                       nil, 
                                       cons(toPut(direct_fifos[1]), nil));

    Empty mod_2 <- mkBinaryMap(2, matmul_t_tile, 
                               cons(fifoToGetS(fifofToFifo(direct_fifos[0])), 
                                    cons(fifoToGetS(fifofToFifo(direct_fifos[1])), nil)), 
                               cons(toPut(direct_fifos[2]), nil));
                               
    Empty mod_3 <- mkPrinter(3, "Output", 
                             cons(fifoToGetS(fifofToFifo(direct_fifos[2])), nil), 
                             nil);
endmodule