package DamValueLane;
import Vector::*;
import GetPut::*;
import RWire::*;
import DamNodeProtocol::*;

// These adapters add no data FIFO. The DAM channel retains a value until
// the actual guarded consumer method accepts it, including under backpressure.
interface DamValueInput#(type t);
    interface Get#(t) value;
    method Bool accepted;
endinterface
interface DamValueOutput#(type t);
    interface Put#(t) value;
    method Bool sent;
endinterface
module mkDamValueInput#(Integer lane,RWire#(Bit#(2112)) frame)(DamValueInput#(t))
    provisos(Bits#(t,n),Add#(n,pad,WireBits));
    PulseWire got <- mkPulseWire;
    Bit#(2112) command=fromMaybe(0,frame.wget);
    interface Get value;
        method ActionValue#(t) get if(isValid(frame.wget) && command[64+lane]==1);
            let bits <- node_input(fromInteger(lane));got.send;
            return unpack(truncate(bits));
        endmethod
    endinterface
    method Bool accepted=got;
endmodule
module mkDamValueOutput#(Integer lane,RWire#(Bit#(2112)) frame)(DamValueOutput#(t))
    provisos(Bits#(t,n),Add#(n,pad,WireBits));
    PulseWire put <- mkPulseWire;
    Bit#(2112) command=fromMaybe(0,frame.wget);
    interface Put value;
        method Action put(t value) if(isValid(frame.wget) && command[1088+lane]==1);
            node_output(fromInteger(lane),zeroExtend(pack(value)));put.send;
        endmethod
    endinterface
    method Bool sent=put;
endmodule
endpackage
