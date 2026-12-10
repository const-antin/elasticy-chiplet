package HybridVCBoundary;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import CommitIfc::*;
import HybridVCTypes::*;
import HybridVCRouter::*;

interface HybridBoundaryLink;
    method Bit#(HybridDataVCs) ready;
    method Action bandwidth_permission(Bool allowed);
    method Bool wants_bandwidth;
    method Bool transferred;
endinterface

// One elastic boundary slot, bypassed when bandwidth is available. With a
// single-entry receiving bank, forcing an extra staging cycle would consume
// its sole reservation and halve sustained throughput. Bypass lets reserve
// and delivery occur together; denied bandwidth retains the reserved flit.
// A receiver reservation is
// metadata, not a second payload queue. Once staged, a flit never waits for
// its VC's consumer: only the separately configured boundary bandwidth.
module mkHybridBoundaryLink#(SendCommit#(HybridDataFlit) source,
                            HybridDataIngress destination)(HybridBoundaryLink);
    FIFOF#(HybridDataFlit) pending <- mkBypassFIFOF;
    Wire#(Bool) permission <- mkDWire(False);
    PulseWire transfer_done <- mkPulseWire;
    rule stage;
        let f = source.dataout;
        pending.enq(f);
        destination.reserve(f.vc);
        source.ack;
    endrule
    rule transfer (permission);
        destination.put_reserved(pending.first);
        pending.deq;
        transfer_done.send;
    endrule
    method Bit#(HybridDataVCs) ready = pending.notFull ? destination.reservation_ready : 0;
    method Action bandwidth_permission(Bool allowed); permission <= allowed; endmethod
    method Bool wants_bandwidth = pending.notEmpty;
    method Bool transferred = transfer_done;
endmodule
endpackage
