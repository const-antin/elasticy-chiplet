// Standalone test for mkCounter in Tag_FlatMapCounter mode.
//
// Tag_FlatMapCounter is "one trigger tile in, N index tiles out", where N is
// read from the trigger tile's own payload -- so it must work across MULTIPLE
// invocations with DIFFERENT counts. That multi-invocation behaviour is the
// thing the decode layer exercises (256 invocations: 32 requests x 8 heads) and
// it has never been tested. dfsim's HwSimCounter implements *different*
// semantics (one output per trigger), so there is no cross-check either.
//
// Feeds counts 3, 2, 4 and expects 0,1,2 | 0,1 | 0,1,2,3.
//
// The producer handshake is load-bearing and easy to get wrong in a testbench:
// `recv.datain` must be driven EVERY cycle with the same value until
// `recv.accept()` goes True, because that is what a real upstream does and what
// lets `compute` re-fire while a count is in flight.
import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import ConfigReg::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import GetPut::*;
import SpecialFIFOs::*;
import TestBase::*;
`include "SCU/Operators/HwSimCounter.bsv"

typedef 3 NumTriggers;

module mkFlatMapCounterTest (Test);
    let c <- mkCounter(0);

    // trigger counts, and the expected flattened output sequence
    Vector#(3, UInt#(16)) counts = cons(3, cons(2, cons(4, nil)));
    Vector#(9, UInt#(16)) expect_seq =
        cons(0, cons(1, cons(2,
        cons(0, cons(1,
        cons(0, cons(1, cons(2, cons(3, nil)))))))));

    Reg#(Bool)        configured   <- mkReg(False);
    Reg#(UInt#(4))    trig_idx     <- mkReg(0);   // which trigger we are feeding
    Reg#(UInt#(4))    out_idx      <- mkReg(0);   // how many outputs seen
    Reg#(UInt#(32))   idle_cycles  <- mkReg(0);
    Reg#(Bool)        finished     <- mkReg(False);

    rule do_config if (!configured);
        c.set_new_config(
            tagged Valid tagged Tag_FlatMapCounter
                FlatMapCounterConfig { input_idx: 0, output_idx: 0 },
            StreamID { id: 0, compute_type: ComputeType_MU });
        configured <= True;
    endrule

    // Drive the current trigger continuously. This is what an upstream does:
    // hold the value until the consumer accepts it.
    // `datain` and `accept()` must live in SEPARATE rules: called together bsc
    // reports G0004 "methods that conflict in parallel", because accept()
    // returns `may_dequeue_input`, which the operator's own compute rule drives
    // from the value datain just supplied -- a combinational path.
    rule feed if (configured && !finished && trig_idx < 3);
        ChannelMessage m = ChannelMessage {
            body: tagged Tag_Data tuple3(
                      tagged Tag_Tile extend(pack(counts[trig_idx])),
                      0,
                      0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
        };
        c.recv.datain(pack(m));
    endrule

    rule advance_trigger if (configured && !finished && trig_idx < 3 && c.recv.accept());
        $display("[fmc] trigger %0d (count=%0d) ACCEPTED", trig_idx, counts[trig_idx]);
        trig_idx <= trig_idx + 1;
    endrule

    rule drain if (configured && !finished);
        let msg = c.send.dataout();
        // dataout() hands back Maybe#(ChannelMessageBits) -- packed bits, not a
        // ChannelMessage -- so unpack before touching fields.
        ChannelMessage m = unpack(fromMaybe(0, msg));
        if (idle_cycles < 40) $display("[fmc-dbg] drain sees valid=%0d body_is_data=%0d",
            pack(isValid(msg)),
            pack(m.body matches tagged Tag_Data .* ? True : False));
        if (isValid(msg) &&& m.body matches tagged Tag_Data .inner) begin
            match {.data, .st, .tst} = inner;
            if (data matches tagged Tag_Tile .val) begin
                UInt#(16) got = unpack(truncate(val));
                $display("[fmc] out[%0d] = %0d (expect %0d) st=%0d",
                         out_idx, got, expect_seq[out_idx], st);
                if (got != expect_seq[out_idx]) begin
                    $display("[fmc] ERROR: out[%0d] expected %0d got %0d",
                             out_idx, expect_seq[out_idx], got);
                    test_failure();
                end
                c.send.ack();
                out_idx <= out_idx + 1;
                idle_cycles <= 0;
                if (out_idx == 8) begin
                    $display("[fmc] all 9 outputs seen across 3 invocations");
                    finished <= True;
                    test_success();
                end
            end
        end else begin
            idle_cycles <= idle_cycles + 1;
            if (idle_cycles > 2000) begin
                $display("[fmc] ERROR: STALLED after %0d outputs (of 9). trig_idx=%0d",
                         out_idx, trig_idx);
                test_failure();
            end
        end
    endrule
endmodule
