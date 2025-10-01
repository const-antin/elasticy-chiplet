import Vector::*;
import FIFO::*;
import GetPut::*;
import InputAdapter::*;
import StmtFSM::*;

interface PreemptionTable_IFC#(
    numeric type num_entries, 
    numeric type depth,
    numeric type num_ports
    );

endinterface

module mkPreemptionTable#(
    Vector#(num_ports, Get#(IntoPreemptMessage)) into_preempt,
    Vector#(num_ports, Put#(FromPreemptMessage)) from_preempt,
    Vector#(num_ports, Get#(StreamID)) preempt_request
) (PreemptionTable_IFC#(num_entries, depth, num_ports));

    Vector#(num_entries, FIFO#(IntoPreemptMessage)) storage <- replicateM(mkSizedFIFO(valueOf(depth)));
    Vector#(num_entries, Reg#(Maybe#(UInt#(32)))) active_read <- replicateM(mkReg(tagged Invalid));

    Reg#(Bool) init <- mkReg(False);

    rule init_myself if (!init);
        init <= True;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(depth)); i = i + 1) begin 
            IntoPreemptMessage msg = tagged Tag_Drained i;
            storage[i].enq(msg);
        end 
    endrule 

    function getid(x);
        UInt#(32) id;
        if (x matches tagged Tag_Storing .ts) begin 
            id = ts.id;
        end else begin 
            id = x.Tag_Drained;
        end 
        return id;
    endfunction 

    for (Int#(32) i = 0; i < fromInteger(valueOf(num_ports)); i = i + 1) begin 
        rule into;
            let in <- into_preempt[i].get();
            let id = getid(in);
            storage[id].enq(in);
        endrule 

        rule outof if (active_read[i] matches tagged Valid .read_from);
            let next <- toGet(storage[read_from]).get();
            from_preempt[i].put(unpack(pack(next)));
            if (next matches tagged Tag_Drained .div) begin 
                active_read[i] <= tagged Invalid;
            end 
        endrule

        rule handle_request if (active_read[i] matches tagged Invalid);
            let req <- preempt_request[i].get();
            active_read[i] <= tagged Valid req;
        endrule 
    end 
endmodule 

module mkPreemptionTableTest();
    Vector#(2, FIFO#(IntoPreemptMessage)) into_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(FromPreemptMessage)) from_preempt <- replicateM(mkFIFO);
    Vector#(2, FIFO#(StreamID)) preempt_request <- replicateM(mkFIFO);

    IntoPreemptMessage drained = tagged Tag_Drained 0;
    ChannelMessage cmsg = ChannelMessage {body: tagged Tag_Data 4, id: 0};
    ChannelMessage cmsg2 = ChannelMessage {body: tagged Tag_Data 5, id: 1};

    PreemptionTable_IFC#(5, 2, 2) pt <- mkPreemptionTable(
        map(toGet, into_preempt), map(toPut, from_preempt), map(toGet, preempt_request)
    );

    mkAutoFSM (
        seq 
            par 
                seq 
                    preempt_request[0].enq(0);
                    action 
                        if (from_preempt[0].first != tagged Tag_Drained 0) begin 
                            $display("ERROR");
                            $finish(-1);
                        end 
                    endaction
                    from_preempt[0].deq();
                    into_preempt[0].enq(tagged Tag_Storing cmsg);
                    into_preempt[0].enq(tagged Tag_Drained 0);
                    preempt_request[0].enq(0);
                    action 
                        if (from_preempt[0].first != tagged Tag_Loading cmsg) begin 
                                $display("ERROR");
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[0].deq();
                    action 
                        if (from_preempt[0].first != tagged Tag_Drained 0) begin 
                                $display("ERROR");
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[0].deq();
                endseq 
                seq 
                    preempt_request[1].enq(1);
                    action 
                        if (from_preempt[1].first != tagged Tag_Drained 1) begin 
                            $display("ERROR");
                            $finish(-1);
                        end 
                    endaction
                    from_preempt[1].deq();
                    into_preempt[1].enq(tagged Tag_Storing cmsg2);
                    into_preempt[1].enq(tagged Tag_Drained 1);
                    preempt_request[1].enq(1);
                    action 
                        if (from_preempt[1].first != tagged Tag_Loading cmsg2) begin 
                                $display("ERROR, received ", fshow(from_preempt[0].first));
                                $finish(-1);
                        end 
                    endaction 
                    from_preempt[1].deq();
                    action 
                        if (from_preempt[1].first != tagged Tag_Drained 1) begin 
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