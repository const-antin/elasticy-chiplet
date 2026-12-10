package HybridVCRegisteredEdge;
import Vector::*;
import RWire::*;
import GetPut::*;
import FIFOF::*;
import CommitIfc::*;
import HybridVCTypes::*;
import HybridVCMesh::*;
import HybridVCRegisteredBoundary::*;

// Atomic-clock external edge. Readiness depends on registered hop credits.
// Optional boundary-only buffers cover the delayed forward/return pipeline;
// interior receiving-bank depths and connection tables remain unchanged.
interface HybridRegisteredEdge;
    interface Put#(HybridDataFlit) data_in;
    interface SendCommit#(HybridDataFlit) data_out;
    interface Vector#(3,Put#(HybridControlWord)) control_in;
    interface Vector#(3,SendCommit#(HybridControlWord)) control_out;
    method Action permissions(Bit#(4) mask);
    method Action feedback_in(Bit#(TAdd#(HybridDataVCs,3)) mask);
    method Bit#(TAdd#(HybridDataVCs,3)) feedback_out;
    // Local adapter activity, not a remote lifecycle/rebinding fence.
    method Bool idle;
    method Bool rx_idle;
    method Bool tx_idle;
endinterface

module mkHybridRegisteredEdge#(HybridMeshEdge physical)(HybridRegisteredEdge);
    HybridBoundaryCredits tx <- mkHybridBoundaryCredits;
    HybridRegisteredIngress rx <- mkHybridRegisteredIngress(physical.data_in);
    Vector#(3,Reg#(UInt#(32))) control_available <-
        replicateM(mkReg(fromInteger(valueOf(HybridBoundaryControlWindow))));
    Vector#(3,PulseWire) control_sent <- replicateM(mkPulseWire);
    Vector#(3,PulseWire) control_received <- replicateM(mkPulseWire);
    Wire#(Bit#(TAdd#(HybridDataVCs,3))) feedback <- mkDWire(0);
    Wire#(Bit#(4)) permitted <- mkDWire(0);

    rule data_feedback;
        tx.returned(truncate(feedback));
    endrule
    rule data_permissions;
        physical.data_permissions.put(permitted[0] == 1 ? tx.ready : 0);
    endrule
    rule control_permissions;
        Bit#(3) mask = 0;
        for (Integer c=0; c<3; c=c+1)
            mask[c] = pack(permitted[c+1] == 1 &&
                (control_available[c] != 0 || feedback[valueOf(HybridDataVCs)+c] == 1));
        physical.control_permissions.put(mask);
    endrule
    Vector#(3,Put#(HybridControlWord)) ci = newVector;
    Vector#(3,SendCommit#(HybridControlWord)) co = newVector;
    for (Integer c=0; c<3; c=c+1) begin
        rule account_control;
            Bool inc = feedback[valueOf(HybridDataVCs)+c] == 1;
            Bool dec = control_sent[c];
            if ((inc && control_available[c] == fromInteger(valueOf(HybridBoundaryControlWindow))) ||
                (dec && control_available[c] == 0 && !inc)) begin
                $display("FATAL registered control credit violation class=%0d",c); $finish(1);
            end
            control_available[c] <= control_available[c] + (inc ? 1 : 0) - (dec ? 1 : 0);
        endrule
        if (valueOf(HybridBoundaryControlExtra) == 0) begin
            ci[c] = interface Put;
                method Action put(HybridControlWord value);
                    physical.control_in[c].enq(value);
                    control_received[c].send;
                endmethod
            endinterface;
        end else begin
            FIFOF#(HybridControlWord) buffer <- mkSizedFIFOF(valueOf(HybridBoundaryControlExtra));
            rule drain_control;
                physical.control_in[c].enq(buffer.first);
                buffer.deq;
            endrule
            ci[c] = interface Put;
                method Action put(HybridControlWord value);
                    buffer.enq(value);
                    control_received[c].send;
                endmethod
            endinterface;
        end
        co[c] = interface SendCommit;
            method HybridControlWord dataout = physical.control_out[c].dataout;
            method Action ack;
                physical.control_out[c].ack;
                control_sent[c].send;
            endmethod
        endinterface;
    end
    interface Put data_in;
        method Action put(HybridDataFlit value); rx.put(value); endmethod
    endinterface
    interface SendCommit data_out;
        method HybridDataFlit dataout = physical.data_out.dataout;
        method Action ack;
            tx.sent(physical.data_out.dataout.vc);
            physical.data_out.ack;
        endmethod
    endinterface
    interface control_in = ci;
    interface control_out = co;
    method Action permissions(Bit#(4) mask); permitted <= mask; endmethod
    method Action feedback_in(Bit#(TAdd#(HybridDataVCs,3)) mask); feedback <= mask; endmethod
    method Bit#(TAdd#(HybridDataVCs,3)) feedback_out;
        return {physical.control_returned,rx.returned};
    endmethod
    method Bool rx_idle = rx.idle;
    method Bool tx_idle;
        Bool empty = tx.idle;
        for (Integer c=0; c<3; c=c+1)
            empty = empty && !control_sent[c] && !control_received[c] &&
                control_available[c] == fromInteger(valueOf(HybridBoundaryControlWindow));
        return empty;
    endmethod
    method Bool idle;
        Bool empty = tx.idle && rx.idle;
        for (Integer c=0; c<3; c=c+1)
            empty = empty && !control_sent[c] && !control_received[c] &&
                control_available[c] == fromInteger(valueOf(HybridBoundaryControlWindow));
        return empty;
    endmethod
endmodule
endpackage
