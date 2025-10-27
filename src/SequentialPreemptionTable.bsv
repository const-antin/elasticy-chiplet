import Arbiter::*;

interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_ports
    );
endinterface

module mkPreemptionTable#(
    Vector#(num_ports, FIFOF#(ChannelMessage)) into_preempt,
    Vector#(num_ports, FIFOF#(ChannelMessage)) from_preempt,
    Vector#(num_ports, FIFOF#(GlobalPortID)) preempt_request
) (PreemptionTable_IFC#(num_entries, depth, num_ports));

    Vector#(num_entries, FIFO#(ChannelMessage)) storage <- replicateM(mkSizedFIFO(valueOf(depth)));
    Reg#(Vector#(num_ports, Maybe#(GlobalPortID))) active_read <- replicateM(mkReg(replicate(tagged Invalid)));

    function UInt#(SizeOf#(GlobalPortID)) idToStorageLocation(x);
        UInt#(SizeOf#(GlobalPortID)) pid = extend(x.pid);
        UInt#(SizeOf#(GlobalPortID)) sid = extend(x.sid.id);
        return fromInteger(valueOf(num_ports)) * sid + pid;
    endfunction 

    rule into;
        let {.p, .in} <- into_preempt.first;
        into_preempt.deq;
        let id = in.id;
        storage[idToStorageLocation(in)].enq(in);
        $display("Storing %s into slot %id", fshow(in), id);
    endrule 

    function find_active_read(x) = findIndex(isValid, active_read);
    rule outof if (find_active_read(active_read) matches tagged Valid .i);
        let read_from = active_read[i].Valid;
        let next = storage[idToStorageLocation(read_from)].first;
        storage[idToStorageLocation(read_from)].deq;
        $display("Sending out of %d", i, fshow(next));
        from_preempt[i].enq(next);
    endrule

    function find_request(x) = findIndex(notEmpty, preempt_request);
    rule handle_request if (find_request(preempt_request) matches tagged Valid .i);
        let req = preempt_request[i].first;
        preempt_request[i].deq;
        $display("Got preempt request from %d for ", i, fshow(req));
        active_read[i] <= tagged Valid req;
    endrule 
endmodule 
