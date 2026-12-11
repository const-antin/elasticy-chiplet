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

    function Action sendTile(UInt#(16) v, StopToken st, TileSt t_st);
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), 0, et, 0),
                id: default_id
            }));
        endaction
    endfunction

    // The stream's end is its own message, forwarded verbatim after the
    // data. Qualifying tiles go out as they arrive, so it never has to
    // release anything buffered.
    function Action sendEnd();
        action
            inputs[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: default_id
            }));
        endaction
    endfunction

    function Action expectTile(UInt#(16) want);
        action
            if (!outputs[0].notEmpty) begin
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected tile %0d to be forwarded, output is empty", want));
                test_failure();
            end else if ((unpack(outputs[0].first)).body matches tagged Tag_Data .inner_tuple &&&
                         tpl_1(inner_tuple) matches tagged Tag_Tile .val &&&
                         val == resize(pack(want))) begin
                outputs[0].deq;
            end else begin
                ChannelMessage got = unpack(outputs[0].first);
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected tile %0d, got: ", want, fshow(got)));
                test_failure();
            end
        endaction
    endfunction

    function Action expectEnd();
        action
            if (!outputs[0].notEmpty) begin
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected a trailing end token"));
                test_failure();
            end else if ((unpack(outputs[0].first)).body matches tagged Tag_EndToken) begin
                outputs[0].deq;
            end else begin
                ChannelMessage got = unpack(outputs[0].first);
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected Tag_EndToken, got: ", fshow(got)));
                test_failure();
            end
        endaction
    endfunction

    function Action expectDrained(String what);
        action
            if (outputs[0].notEmpty) begin
                ChannelMessage got = unpack(outputs[0].first);
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: ", what, " left a surplus message: ", fshow(got)));
                test_failure();
            end
        endaction
    endfunction

    function Action configure(TileSt rank);
        action
            let x <- meta_unit.set_new_config(tagged Valid tagged Tag_TakeLast TakeLastConfig {
                input_idx: 0,
                output_idx: 0,
                rank: rank
            }, StreamID{ id: 0, compute_type: ComputeType_MU });
            test_my_id <= tagged Valid default_id;
        endaction
    endfunction

    mkAutoFSM(
        seq
            configure(1);

            // Scenario 1, a flat single-invocation stream of single-tile
            // steps: no logical level closes until the very last step, so
            // only that tile carries t_st >= 1 and only it survives.
            sendTile(10, 2, 0);
            sendTile(11, 2, 0);
            sendTile(12, 2, 1);
            sendEnd();

            delay(20);

            expectTile(12);
            // The surviving tile and the stream's end are separate messages,
            // so they can never collide on the output port: the tile is
            // acked first, and only then is the terminal token sent.
            expectEnd();

            action
                if (!outputs[0].notEmpty) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: expected the et=1 tile to be forwarded, output is empty"));
                    test_failure();
                end else if ((unpack(outputs[0].first)).body matches tagged Tag_Data .inner_tuple &&&
                             tpl_1(inner_tuple) matches tagged Tag_Tile .val &&&
                             val == resize(pack(16'd12))) begin
                    if (tpl_3(inner_tuple) != 1) begin
                        `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: forwarded tile lost its end token"));
                        test_failure();
                    end
                    outputs[0].deq;
                end else begin
                    ChannelMessage got = unpack(outputs[0].first);
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: unexpected output: ", fshow(got)));
                    test_failure();
                end
            endaction

            // Scenario 2, the regression: a downtiled multi-context Scan
            // output, out_shape (1,3,2,2). Each of the 3 steps carries a 2x2
            // logical tile as 4 physical tiles, one control context each,
            // so `st` repeats 0,1,0,2 within every step while `t_st` stays
            // constant across the step (0, 0, then 2). All FOUR physical tiles of
            // the final step must survive, since each is an independent loop
            // carry. Judging by `st` instead read the interior drops as six
            // invocation closes and over-fed a writer expecting four, which
            // is what deadlocked flash attention's multictx_s4.
            //
            // The outputs are depth-1 pipeline FIFOs, so each surviving
            // physical tile is drained before the next is sent; the 8 interior
            // ones produce no output and need no draining.
            configure(1);

            sendTile(10, 0, 0);
            sendTile(11, 1, 0);
            sendTile(12, 0, 0);
            sendTile(13, 2, 0);
            sendTile(20, 0, 0);
            sendTile(21, 1, 0);
            sendTile(22, 0, 0);
            sendTile(23, 2, 0);

            delay(20);
            expectDrained("interior physical tiles");

            sendTile(30, 0, 2);
            delay(10);
            expectTile(30);

            sendTile(31, 1, 2);
            delay(10);
            expectTile(31);

            sendTile(32, 0, 2);
            delay(10);
            expectTile(32);

            sendTile(33, 4, 2);
            delay(10);
            expectTile(33);

            sendEnd();
            delay(20);
            expectEnd();

            action
                expectDrained("multi-context stream");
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
