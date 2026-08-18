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

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMETAUNIT
    `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args
`else
    `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args
`endif

// Exercises TakeLast through the FULL ReconfigurableMetaUnit demux/dequeue
// plumbing (not just mkTakeLast in isolation) -- this is the level at which
// a previous version of this test suite would have caught an incomplete
// wiring (input demux connected but output/set_new_config/
// all_outputs_end_token_dequeued left unconnected), which silently hung
// real fabric runs instead of failing a fast unit test.
module mkReconfigurableMetaUnitTakeLastTest (Test);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());

    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs,
        outputs,
        test_my_id,
        0
    );

    let default_id = GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};

    function Action sendTile(UInt#(16) v);
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0),
                id: default_id
            }));
        endaction
    endfunction

    // The stream's end is its own message. For TakeLast it is also what
    // RELEASES the held tile: the genuinely-final tile has no successor to
    // prove it was last, so nothing else can free it.
    function Action sendEnd();
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: default_id
            }));
        endaction
    endfunction

    mkAutoFSM(
        seq
            action
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_TakeLast TakeLastConfig {
                    input_idx: 0,
                    output_idx: 0
                }, StreamID{ id: 0, compute_type: ComputeType_MU });
                test_my_id <= tagged Valid default_id;
            endaction

            // One uniform sub-stream: every tile carries the same st, so no
            // interior per-invocation close ever fires and only the final
            // tile survives.
            sendTile(10);
            sendTile(11);
            sendTile(12);
            sendEnd();

            delay(20);

            action
                if (!outputs[0].notEmpty) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected the last tile to be forwarded, output is empty"));
                    test_failure();
                end else if ((unpack(outputs[0].first)).body matches tagged Tag_Data .inner_tuple &&&
                             tpl_1(inner_tuple) matches tagged Tag_Tile .val &&&
                             val == resize(pack(16'd12))) begin
                    outputs[0].deq;
                end else begin
                    ChannelMessage got = unpack(outputs[0].first);
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: unexpected output: ", fshow(got)));
                    test_failure();
                end
            endaction

            // The flushed tile and the stream's end are now separate
            // messages, so they can never collide on the output port: the
            // tile is acked first, and only then is the terminal token sent.
            action
                if (!outputs[0].notEmpty) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected a trailing end token after the flushed tile"));
                    test_failure();
                end else if ((unpack(outputs[0].first)).body matches tagged Tag_EndToken) begin
                    outputs[0].deq;
                end else begin
                    ChannelMessage got = unpack(outputs[0].first);
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected Tag_EndToken, got: ", fshow(got)));
                    test_failure();
                end
            endaction

            action
                if (outputs[0].notEmpty) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: TakeLast forwarded more than one tile"));
                    test_failure();
                end
                if (!meta_unit.all_outputs_end_token_dequeued()) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: end-token-dequeued flag not set after the terminal token was acked"));
                    test_failure();
                end
            endaction

            action
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("SUCCESS: TakeLast test passed"));
                test_success();
            endaction
        endseq
    );
endmodule
