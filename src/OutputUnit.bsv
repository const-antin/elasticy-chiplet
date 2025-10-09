import Vector::*;
import Types::*;
import GetPut::*;
import StmtFSM::*;
import FIFO::*;
import FShow::*;

interface OutputUnit_IFC;
    method Action configure(Maybe#(Tuple2#(StreamID, StreamID)) new_config);
endinterface

module mkOutputUnit#(
    GetS#(ChannelMessage) in,
    Put#(ChannelMessage) out
) (OutputUnit_IFC);

    Reg#(Maybe#(Tuple2#(StreamID, StreamID))) cfg <- mkReg(tagged Invalid);

    rule pass if (cfg matches tagged Valid {.old_sid, .new_sid} &&& in.first.id.sid == old_sid); 
        let to_edit = in.first;
        to_edit.id.sid = new_sid;
        out.put(to_edit);
        in.deq();
    endrule 

    rule error if (cfg matches tagged Valid {.old_sid, .new_sid} &&& in.first.id.sid != old_sid); 
        $display("ERROR: Got data with SID mismatch in mkOutputUnit: Got data with SID %0.2d, but the unit is configured to SID %0.2d -> %0.2d", in.first.id.sid, old_sid, new_sid); 
        $finish(-1);
    endrule 

    method Action configure(Maybe#(Tuple2#(StreamID, StreamID)) new_config); 
        cfg <= new_config;
    endmethod 
endmodule 

// This one should pass
module mkOutputUnitTest (Empty);
    let in <- mkFIFO();
    let out <- mkFIFO();

    let ou <- mkOutputUnit(fifoToGetS(in), toPut(out));

    let msg_1 = ChannelMessage {
        body: tagged Tag_EndToken,
        id: GlobalPortID {sid: 0, pid: 1}
    };

    let msg_2 = ChannelMessage {
        body: tagged Tag_EndToken,
        id: GlobalPortID {sid: 2, pid: 2}
    };

    let fsm <- mkAutoFSM(
        par 
            seq 
                ou.configure(tagged Valid tuple2(0, 3));
                in.enq(msg_1);
                ou.configure(tagged Valid tuple2(2, 4));
                in.enq(msg_2);
            endseq 
            while (True) 
                action 
                    $display("Output: ", fshow(out.first));
                    out.deq;
                endaction 
        endpar 
    );
endmodule 

// This one should error out
module mkOutputUnitErrorTest (Empty);
    let in <- mkFIFO();
    let out <- mkFIFO();

    let ou <- mkOutputUnit(fifoToGetS(in), toPut(out));

    let msg_1 = ChannelMessage {
        body: tagged Tag_EndToken,
        id: GlobalPortID {sid: 0, pid: 1}
    };

    let fsm <- mkAutoFSM(
        par 
            seq 
                ou.configure(tagged Valid tuple2(0, 3));
                in.enq(msg_1);
                ou.configure(tagged Valid tuple2(2, 4));
                in.enq(msg_1);
            endseq 
            while (True) 
                action 
                    $display("Output: ", fshow(out.first));
                    out.deq;
                endaction 
        endpar 
    );
endmodule 