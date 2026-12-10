import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import GetPut::*;

// (no debug flags used; DebugFlags.bsv include removed -- CHECKLIST [T12])
`ifdef DEBUG_RECONFIGURABLEMETAUNIT
    `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args
`else
    `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args
`endif

// Exercises Tag_FlatMapCounter through the FULL ReconfigurableMetaUnit
// demux/dequeue plumbing, for exactly the reason the TakeLast test next door
// documents: mkCounter passes in isolation while the fabric hangs, because the
// metaunit wiring is a separate thing from the operator.
//
// Concretely, `Tag_Counter` is a pure source ("Counter has no input, only
// output"), so `counter.recv` was never driven in the demux block or included
// in the `deq_from[0]` accept chain. `Tag_FlatMapCounter` IS triggered -- it
// reads its per-invocation count out of each trigger tile -- so it received
// nothing, its trigger branch never fired, `max_to_use` stayed 0, and it
// silently emitted NOTHING. That dried out the GH#3 ragged-padding mask and
// deadlocked the decode layer ~4500 cycles in, with no error anywhere.
//
// One trigger tile carrying N must produce N index tiles 0..N-1, and it must
// do that repeatedly with DIFFERENT N (the decode layer runs 256 invocations:
// 32 requests x 8 heads).
module mkReconfigurableMetaUnitFlatMapCounterTest (Test);
    let inputs  <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());

    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, outputs, test_my_id, 0
    );

    let default_id = GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};

    // A trigger tile whose payload IS the count, matching how `ctr_for_mask`
    // (RepeatStatic of the seq_len metadata) presents it in the real graph.
    function Action sendTrigger(UInt#(16) count);
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(count)), 0, 0),
                id: default_id
            }));
        endaction
    endfunction

    function Action sendEnd();
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: default_id
            }));
        endaction
    endfunction

    function Action expectIndex(UInt#(16) want);
        action
            if (!outputs[0].notEmpty) begin
                $display("FAIL: expected index %0d, output empty (counter emitted nothing)", want);
                test_failure();
            end else if ((unpack(outputs[0].first)).body matches tagged Tag_Data .inner &&&
                         tpl_1(inner) matches tagged Tag_Tile .val &&&
                         val == resize(pack(want))) begin
                $display("  ok: index %0d", want);
                outputs[0].deq;
            end else begin
                ChannelMessage got = unpack(outputs[0].first);
                $display("FAIL: expected index %0d, got: ", want, fshow(got));
                test_failure();
            end
        endaction
    endfunction

    function Action configure();
        action
            let x <- meta_unit.set_new_config(
                tagged Valid tagged Tag_FlatMapCounter FlatMapCounterConfig {
                    input_idx: 0,
                    output_idx: 0
                }, StreamID{ id: 0, compute_type: ComputeType_MU });
            test_my_id <= tagged Valid default_id;
        endaction
    endfunction

    mkAutoFSM(
        seq
            configure();

            // Invocation 1: count 3 -> 0,1,2
            sendTrigger(3);
            delay(30);
            expectIndex(0); expectIndex(1); expectIndex(2);

            // Invocation 2, DIFFERENT count: 2 -> 0,1. This is the
            // multi-invocation behaviour the decode layer depends on.
            sendTrigger(2);
            delay(30);
            expectIndex(0); expectIndex(1);

            sendEnd();
            delay(30);
            action
                $display("PASS: flatmap counter emitted 0,1,2 then 0,1 through the metaunit");
                test_success();
            endaction
        endseq
    );
endmodule
