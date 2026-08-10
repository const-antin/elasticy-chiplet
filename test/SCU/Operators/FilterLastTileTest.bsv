import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import DebugFlags::*;
import TestBase::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;

`include "src/DebugFlags.bsv"
`include "src/SCU/Operators/FilterLastTile.bsv"

module mkFilterLastTileSmokeTest (Test);
    let f <- mkFilterLastTile(0);
    rule fin;
        test_success();
    endrule
endmodule

module mkFilterLastTileTest (Test);
    let f <- mkFilterLastTile(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    // NOTE: mkConnection(RecvCommit#(ChannelMessageBits), FIFOF#(ChannelMessage))
    // has no Connectable instance in this bsc/library version (confirmed broken
    // the same way for pre-existing tests, e.g. RotateTest.bsv/Flatten.bsv) - the
    // instance only bridges identically-typed FIFOF#(t)<->RecvCommit#(t). Drive
    // recv manually instead, mirroring the known-working pattern in
    // DeparallelizeTest.bsv.
    FIFOF#(ChannelMessageBits) input_fifo <- mkSizedFIFOF(8);

    rule send_input if (input_fifo.notEmpty);
        f.recv.datain(input_fifo.first);
    endrule
    rule ack_input if (f.recv.accept());
        input_fifo.deq();
    endrule

    function ChannelMessageBits mkMsg(Tile t, StopToken st, EndToken et, TileSt tst);
        return pack(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, et, tst), id: default_id });
    endfunction

    function Tuple4#(Data, StopToken, EndToken, TileSt) extractDSET(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .tst}: return tuple4(d, st, et, tst);
            default: return tuple4(?, ?, ?, ?);
        endcase
    endfunction

    Maybe#(ReconfigurableMetaUnitConfig) cfg = tagged Valid tagged Tag_FilterLastTile FilterLastTileConfig {
        input_idx: 0,
        output_idx: 0
    };

    mkAutoFSM(seq
        action
            let x <- f.set_new_config(cfg);
        endaction
        // n=3: expect tokens [2, 2, 1], with the last one's st/t_st/et
        // promoted by 1 relative to the trigger's (st=5, et=1, t_st=2).
        action
            input_fifo.enq(mkMsg(3, 5, 1, 2));
        endaction
        await(isValid(f.send.dataout()));
        action
            let {d, st, et, tst} = extractDSET(f.send.dataout().Valid);
            if (d != tagged Tag_Tile zeroExtend(2'b10)) begin
                $display("ERROR: expected marker 2 (not-last), got ", fshow(d)); test_failure();
            end
            if (st != 2 || et != 0) begin
                $display("ERROR: token 1 should be st=2 et=0, got st=%d et=%d", st, et); test_failure();
            end
            f.send.ack();
        endaction
        await(isValid(f.send.dataout()));
        action
            let {d, st, et, tst} = extractDSET(f.send.dataout().Valid);
            if (st != 2 || et != 0) begin
                $display("ERROR: token 2 should be st=2 et=0, got st=%d et=%d", st, et); test_failure();
            end
            f.send.ack();
        endaction
        await(isValid(f.send.dataout()));
        action
            let {d, st, et, tst} = extractDSET(f.send.dataout().Valid);
            if (d != tagged Tag_Tile zeroExtend(2'b01)) begin
                $display("ERROR: expected marker 1 (last), got ", fshow(d)); test_failure();
            end
            if (st != 6 || et != 1 || tst != 3) begin
                $display("ERROR: last token should be st=6 et=1 t_st=3, got st=%d et=%d t_st=%d", st, et, tst); test_failure();
            end
            f.send.ack();
        endaction
        test_success();
    endseq);
endmodule
