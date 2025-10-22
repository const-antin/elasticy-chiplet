import Vector::*;
import FIFO::*;
import GetPut::*;
import InputAdapter::*;
import StmtFSM::*;
import Types::*;

interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_ports
    );

endinterface

module mkPreemptionTable#(
    Vector#(num_ports, Get#(ChannelMessage)) into_preempt,
    Vector#(num_ports, Put#(ChannelMessage)) from_preempt,
    Vector#(num_ports, Get#(GlobalPortID)) preempt_request
) (PreemptionTable_IFC#(num_entries, depth, num_ports));

    Vector#(num_entries, FIFO#(ChannelMessage)) storage <- replicateM(mkSizedFIFO(valueOf(depth)));
    Vector#(num_entries, Reg#(Maybe#(GlobalPortID))) active_read <- replicateM(mkReg(tagged Invalid));

    Reg#(Bool) init <- mkReg(False);

    function UInt#(SizeOf#(GlobalPortID)) idToStorageLocation(x);
        UInt#(SizeOf#(GlobalPortID)) pid = extend(x.pid);
        UInt#(SizeOf#(GlobalPortID)) sid = extend(x.sid.id);
        return fromInteger(valueOf(num_ports)) * sid + pid;
    endfunction 

    for (Int#(32) i = 0; i < fromInteger(valueOf(num_ports)); i = i + 1) begin 
        rule into;
            let in <- into_preempt[i].get();
            let id = in.id;
            storage[idToStorageLocation(id)].enq(in);
            $display("Storing %s into slot %id", fshow(in), id);
        endrule 

        rule outof if (active_read[i] matches tagged Valid .read_from);
            let next <- toGet(storage[idToStorageLocation(read_from)]).get();
            $display("Sending out of %d", i, fshow(next));
            from_preempt[i].put(unpack(pack(next)));
        endrule

        rule handle_request;
            let req <- preempt_request[i].get();
            $display("Got preempt request from %d for ", i, fshow(req));
            active_read[i] <= tagged Valid req;
        endrule 
    end 
endmodule 

module mkPreemptionTableTest();
    Vector#(2, FIFO#(ChannelMessage)) into_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(ChannelMessage)) from_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(GlobalPortID)) preempt_request <- replicateM(mkFIFO);

    let sid_zero = InstructionIdx { id: 0, compute_type: ComputeType_IO };
    let sid_one = InstructionIdx { id: 1, compute_type: ComputeType_IO };

    GlobalPortID sid0pid0 = GlobalPortID {sid: sid_zero, pid: 0};
    GlobalPortID sid1pid0 = GlobalPortID {sid: sid_one, pid: 0};
    ChannelMessage cmsg = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0), id: GlobalPortID {sid: sid_zero, pid: 0}, ctr: 0};
    ChannelMessage cmsg2 = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0), id: GlobalPortID {sid: sid_one, pid: 0}, ctr: 0};

    PreemptionTable_IFC#(5, 2, 2) pt <- mkPreemptionTable(
        map(toGet, into_preempt), map(toPut, from_preempt), map(toGet, preempt_request)
    );

    mkAutoFSM (
        seq 
            par 
                seq 
                    preempt_request[0].enq(sid0pid0);
                    into_preempt[0].enq(cmsg);
                    preempt_request[0].enq(sid0pid0);
                    action 
                        if (from_preempt[0].first != cmsg) begin 
                                $display("ERROR, got ", fshow(from_preempt[0].first));
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[0].deq();
                endseq 
                seq 
                    preempt_request[1].enq(sid1pid0);
                    into_preempt[1].enq(cmsg2);
                    preempt_request[1].enq(sid1pid0);
                    action 
                        if (from_preempt[1].first != cmsg2) begin 
                                $display("ERROR, received ", fshow(from_preempt[0].first));
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[1].deq();
                endseq 
            endpar 
            $display("SUCCESS");
        endseq 
    );
endmodule 