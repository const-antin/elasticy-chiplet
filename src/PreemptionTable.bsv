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
    Vector#(num_ports, Get#(IntoPreemptMessage)) into_preempt,
    Vector#(num_ports, Put#(FromPreemptMessage)) from_preempt,
    Vector#(num_ports, Get#(GlobalPortID)) preempt_request
) (PreemptionTable_IFC#(num_entries, depth, num_ports));

    Vector#(num_entries, FIFO#(IntoPreemptMessage)) storage <- replicateM(mkSizedFIFO(valueOf(depth)));
    Vector#(num_entries, Reg#(Maybe#(GlobalPortID))) active_read <- replicateM(mkReg(tagged Invalid));

    Reg#(Bool) init <- mkReg(False);

    rule init_myself if (!init);
        init <= True;
        for (UInt#(SizeOf#(GlobalPortID)) i = 0; i < fromInteger(valueOf(num_entries)); i = i + 1) begin 
            GlobalPortID pid = GlobalPortID {sid: truncate(i / fromInteger(valueOf(num_ports))), pid: truncate(i % fromInteger(valueOf(num_ports)))};
            IntoPreemptMessage msg = tagged Tag_Drained pid;
            $display("Putting into storage: ", fshow(msg));
            storage[i].enq(msg);
        end 
    endrule 

    function getid(x);
        GlobalPortID id;
        if (x matches tagged Tag_Storing .ts) begin 
            id = ts.id;
        end else begin 
            id = x.Tag_Drained;
        end 
        return id;
    endfunction 

    function UInt#(SizeOf#(GlobalPortID)) idToStorageLocation(x);
        UInt#(SizeOf#(GlobalPortID)) pid = extend(x.pid);
        UInt#(SizeOf#(GlobalPortID)) sid = extend(x.sid);
        return fromInteger(valueOf(num_ports)) * sid + pid;
    endfunction 

    for (Int#(32) i = 0; i < fromInteger(valueOf(num_ports)); i = i + 1) begin 
        rule into;
            let in <- into_preempt[i].get();
            let id = getid(in);
            storage[idToStorageLocation(id)].enq(in);
            $display("Storing %s into slot %id", fshow(in), id);
        endrule 

        (*preempts = "outof, alt" *)
        rule outof if (active_read[i] matches tagged Valid .read_from);
            let next <- toGet(storage[idToStorageLocation(read_from)]).get();
            $display("Sending out of %d", i, fshow(next));
            from_preempt[i].put(unpack(pack(next)));
            if (next matches tagged Tag_Drained .div) begin 
                $display("Done reading for port %d", i);
                active_read[i] <= tagged Invalid;
            end 
        endrule

        rule alt if (active_read[i] matches tagged Valid .read_from);
            $display("Alt for Active read[%d]: ", i, fshow(active_read[i]));
            let next <- toGet(storage[idToStorageLocation(read_from)]).get();
            $display("Not sending out of %d", i, fshow(next));

        endrule 

        rule handle_request;
            if (active_read[i] matches tagged Invalid) begin 
                let req <- preempt_request[i].get();
                $display("Got preempt request from %d for ", i, fshow(req));
                active_read[i] <= tagged Valid req;
            end else begin 
                // $display("Coludn't handle request because pending one is active.");
            end 
        endrule 
    end 
endmodule 

module mkPreemptionTableTest();
    Vector#(2, FIFO#(IntoPreemptMessage)) into_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(FromPreemptMessage)) from_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(GlobalPortID)) preempt_request <- replicateM(mkFIFO);

    GlobalPortID sid0pid0 = GlobalPortID {sid: 0, pid: 0};
    GlobalPortID sid1pid0 = GlobalPortID {sid: 1, pid: 0};
    IntoPreemptMessage drained = tagged Tag_Drained sid0pid0;
    ChannelMessage cmsg = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 4, 0), id: GlobalPortID {sid: 0, pid: 0}};
    ChannelMessage cmsg2 = ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 5, 0), id: GlobalPortID {sid: 1, pid: 0}};

    PreemptionTable_IFC#(5, 2, 2) pt <- mkPreemptionTable(
        map(toGet, into_preempt), map(toPut, from_preempt), map(toGet, preempt_request)
    );

    mkAutoFSM (
        seq 
            par 
                seq 
                    preempt_request[0].enq(sid0pid0);
                    action 
                        if (from_preempt[0].first != tagged Tag_Drained sid0pid0) begin 
                            $display("ERROR");
                            $finish(-1);
                        end 
                    endaction
                    from_preempt[0].deq();
                    into_preempt[0].enq(tagged Tag_Storing cmsg);
                    into_preempt[0].enq(tagged Tag_Drained sid0pid0);
                    preempt_request[0].enq(sid0pid0);
                    action 
                        if (from_preempt[0].first != tagged Tag_Loading cmsg) begin 
                                $display("ERROR");
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[0].deq();
                    action 
                        if (from_preempt[0].first != tagged Tag_Drained sid0pid0) begin 
                                $display("ERROR");
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[0].deq();
                endseq 
                seq 
                    preempt_request[1].enq(sid1pid0);
                    action 
                        if (from_preempt[1].first != tagged Tag_Drained sid1pid0) begin 
                            $display("ERROR");
                            $finish(-1);
                        end 
                    endaction
                    from_preempt[1].deq();
                    into_preempt[1].enq(tagged Tag_Storing cmsg2);
                    into_preempt[1].enq(tagged Tag_Drained sid1pid0);
                    preempt_request[1].enq(sid1pid0);
                    action 
                        if (from_preempt[1].first != tagged Tag_Loading cmsg2) begin 
                                $display("ERROR, received ", fshow(from_preempt[0].first));
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[1].deq();
                    action 
                        if (from_preempt[1].first != tagged Tag_Drained sid1pid0) begin 
                            $display("ERROR");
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