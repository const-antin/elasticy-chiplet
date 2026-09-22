import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import StepParallelize::*;
import TiledReshape::*;
import Flatten::*;
import Rotate::*;
import PromoteOuter::*;

`ifndef LANE_TILES
`define LANE_TILES 2
`endif
`ifndef PHYSICAL_ROWS
`define PHYSICAL_ROWS 1
`endif

(* synthesize *)
module mkSharedWeightBoundaryProbe(Empty);
`ifdef NORMALIZE_BOUNDARIES
    let clip <- mkFlatten(0);
    Vector#(4, Rotate_IFC) rotate <- replicateM(mkRotate(0));
    Vector#(4, PromoteOuter_IFC) promote <- replicateM(mkPromoteOuter(0));
    Vector#(4, FIFOF#(ChannelMessageBits)) lookA <- replicateM(mkSizedFIFOF(4));
    Vector#(4, FIFOF#(ChannelMessageBits)) lookB <- replicateM(mkSizedFIFOF(4));
    Vector#(4, FIFOF#(ChannelMessageBits)) splitQ <- replicateM(mkSizedFIFOF(4));
`endif
    Integer laneTiles = `LANE_TILES;
    Integer physicalRows = `PHYSICAL_ROWS;
    Integer totalTiles = 4 * laneTiles * physicalRows;
    let split <- mkStepParallelize(0);
    Vector#(4, TileReshape_IFC) reshape <- replicateM(mkTiledReshape(0));
    Vector#(4, FIFOF#(ChannelMessageBits)) lanes <- replicateM(mkSizedFIFOF(4));
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) tx <- mkReg(0);
    Vector#(4, Reg#(UInt#(8))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(StopToken)) lastSt <- replicateM(mkReg(0));
    Vector#(4, Reg#(Bool)) ended <- replicateM(mkReg(False));
    rule tick;
        cycle <= cycle+1;
        if (cycle > 1000) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
`ifdef NORMALIZE_BOUNDARIES
        clip.set_new_config(tagged Valid tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 });
        for (Integer i=0; i<4; i=i+1) begin
            rotate[i].set_new_config(tagged Valid tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: cons(0, cons(1, nil)) });
            promote[i].set_new_config(tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: cons(0, cons(1, nil)), output_idx: 0 });
        end
`endif
        split.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {
            input_idx: 0, output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil)))),
            par_factor: 4, rank: 2, switch_cycles: replicate(1)});
        for (Integer i=0; i<4; i=i+1)
            reshape[i].set_new_config(tagged Valid tagged Tag_TiledReshape TiledReshapeConfig {
                input_idx: 0, output_idx: 0, chunk_size: fromInteger(laneTiles), num_rows: fromInteger(physicalRows), num_cols: 1, pad_value: tagged Invalid});
    endrule
    rule drive(cycle > 0 && tx <= fromInteger(totalTiles));
        ChannelMessageBody b = tx == fromInteger(totalTiles) ? tagged Tag_EndToken :
            tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tx)), tx == fromInteger(totalTiles-1) ? 3 : ((tx+1) % fromInteger(physicalRows) == 0 ? 2 : 1), 0);
`ifdef NORMALIZE_BOUNDARIES
        clip.recv.datain(pack(ChannelMessage
`else
        split.recv.datain(pack(ChannelMessage
`endif {body:b, id:GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_IO},pid:0}}));
    endrule
`ifdef NORMALIZE_BOUNDARIES
    rule advance(cycle > 0 && tx <= fromInteger(totalTiles) && clip.recv.accept()); tx <= tx+1; endrule
    rule clip_to_split(cycle > 0);
        if (clip.send.dataout() matches tagged Valid .b) split.recv.datain(b);
    endrule
    rule clip_ack(cycle > 0 && split.recv.accept()); clip.send.ack(); endrule
`else
    rule advance(cycle > 0 && tx <= fromInteger(totalTiles) && split.recv.accept()); tx <= tx+1; endrule
`endif
    for (Integer i=0; i<4; i=i+1) begin
        rule connect(cycle > 0);
            if (split.send[i].dataout() matches tagged Valid .b) begin
`ifdef NORMALIZE_BOUNDARIES
                splitQ[i].enq(b);
`else
                lanes[i].enq(b);
`endif
                split.send[i].ack();
            end
        endrule
`ifdef NORMALIZE_BOUNDARIES
        rule drive_rotate(cycle > 0); rotate[i].recv.datain(splitQ[i].first); endrule
        rule ack_rotate(cycle > 0 && rotate[i].recv.accept()); splitQ[i].deq(); endrule
        rule rotate_a(cycle > 0);
            if (rotate[i].send_1.dataout() matches tagged Valid .b) begin lookA[i].enq(b); rotate[i].send_1.ack(); end
        endrule
        rule rotate_b(cycle > 0);
            if (rotate[i].send_2.dataout() matches tagged Valid .b) begin lookB[i].enq(b); rotate[i].send_2.ack(); end
        endrule
        rule drive_a(cycle > 0); promote[i].recv_1.datain(lookA[i].first); endrule
        rule drive_b(cycle > 0); promote[i].recv_2.datain(lookB[i].first); endrule
        rule ack_a(cycle > 0 && promote[i].recv_1.accept()); lookA[i].deq(); endrule
        rule ack_b(cycle > 0 && promote[i].recv_2.accept()); lookB[i].deq(); endrule
        rule promote_out(cycle > 0);
            if (promote[i].send.dataout() matches tagged Valid .b) begin lanes[i].enq(b); promote[i].send.ack(); end
        endrule
`endif
        rule drive_reshape(cycle > 0); reshape[i].recv.datain(lanes[i].first); endrule
        rule ack_reshape(cycle > 0 && reshape[i].recv.accept()); lanes[i].deq(); endrule
        rule receive_output(cycle > 0 && cycle % fromInteger(i+2) == 0);
            if (reshape[i].send.dataout() matches tagged Valid .b) begin
                ChannelMessage m=unpack(b);
                if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
                    if (d matches tagged Tag_Tile .payload) begin
                        UInt#(8) logicalTile = received[i] / fromInteger(physicalRows);
                        UInt#(8) physicalTile = received[i] % fromInteger(physicalRows);
                        UInt#(8) expected = (logicalTile * 4 + fromInteger(i)) * fromInteger(physicalRows) + physicalTile;
                        if (payload != zeroExtend(pack(expected)) || tst != 0) begin
                            $display("FAIL payload/t_st lane=%0d tile=%0d", i, received[i]); $finish(1);
                        end
                    end
                    received[i] <= received[i]+1; lastSt[i]<=st;
                end else if (m.body matches tagged Tag_EndToken) ended[i]<=True;
                reshape[i].send.ack();
            end
        endrule
    end
    rule verify(ended[0] && ended[1] && ended[2] && ended[3]);
        Bool ok=True;
        for (Integer i=0;i<4;i=i+1) begin
            $display("lane=%0d count=%0d terminal_st=%0d expected=4",i,received[i],lastSt[i]);
            ok=ok && received[i]==fromInteger(laneTiles*physicalRows) && lastSt[i]==4;
        end
        if (ok) $display("PASS per-lane outer boundary");
        else $display("FAIL per-lane outer boundary");
        $finish(ok ? 0 : 1);
    endrule
endmodule
