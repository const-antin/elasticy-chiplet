import TestBase::*;
import ReconfigurableMemoryUnit::*;
import OffChipCredit::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;

// Credit-less passthrough bufferize test.
//
// A bufferize configured with passthrough:True must self-drain: with NO external
// read token it forwards every stored tile to its data output, in order, followed
// by the standalone end-of-stream marker. The stream is long enough to span several
// sets so the continuous linked list / cross-set links are exercised.
// Nonzero rank and nested boundaries must remain transparent to st and t_st.
module mkPMUPassthroughStreamTest(Test);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) fifos_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkFIFOF);

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let memory_unit <- mkMemoryUnit(fifos_in, fifos_out, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    Reg#(UInt#(32)) gen_ctr  <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr <- mkReg(0);
    Reg#(Bool)      saw_end  <- mkReg(False);
    Reg#(UInt#(32)) watchdog <- mkReg(0);

    UInt#(32) num_tiles = 40;

    // Self-terminating watchdog: passthrough must complete quickly; if it stalls,
    // fail loudly instead of hanging the simulation forever.
    rule tick;
        watchdog <= watchdog + 1;
        if (watchdog > 200000) begin
            $display("FAIL: TIMEOUT after %0d cycles (recv_ctr=%0d)", watchdog, recv_ctr);
            $finish(1);
        end
    endrule

    mkAutoFSM(
        seq
            action
                let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096,
                    evict_priority: tagged Invalid,
                    accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 1, rank: 0, promotes: False },
                    parallel: tagged Invalid,
                    accum_reduces_t_st_level: False,
                    token_promotes_t_st_level: False,
                    passthrough: True
                });
                $display("config result: ", fshow(x));
            endaction
            action endaction
            par
                // Producer: push num_tiles data tiles, then the standalone end token
                // as its own trailing beat.
                seq
                    while (gen_ctr < num_tiles)
                        seq
                            action
                                Tile data = extend(pack(gen_ctr));
                                Bool last = (gen_ctr + 1 == num_tiles);
                                StopToken st = last ? 3 : ((gen_ctr % 4 == 3) ? 2 : 0);
                                TileSt tst = last ? 2 : ((gen_ctr % 4 == 3) ? 1 : 0);
                                let x = tuple3(tagged Tag_Tile data, st, tst);
                                fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Data x,
                                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
                                gen_ctr <= gen_ctr + 1;
                                $display("[%0t] generated tile %0d (last=%0d)", $time, gen_ctr, last);
                            endaction
                        endseq
                    action
                        fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken,
                            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
                        $display("[%0t] generated trailing END TOKEN", $time);
                    endaction
                endseq
                // Consumer: expect num_tiles tiles in order, then a standalone end
                // token as the final beat -- never before the last tile.
                while (!saw_end)
                    seq
                        action
                            ChannelMessage tk = unpack(fifos_out[0].first);
                            fifos_out[0].deq;
                            if (tk.body matches tagged Tag_EndToken) begin
                                if (recv_ctr != num_tiles) begin
                                    $display("FAIL: premature end token after %0d of %0d tiles",
                                             recv_ctr, num_tiles);
                                    $finish(1);
                                end
                                saw_end <= True;
                                $display("[%0t] received trailing END TOKEN after %0d tiles",
                                         $time, recv_ctr);
                            end else begin
                                let {data, st, tst} = tk.body.Tag_Data;
                                Tile got = data.Tag_Tile;
                                if (got != extend(pack(recv_ctr))) begin
                                    $display("FAIL: out-of-order tile: got %0d expected %0d", got, recv_ctr);
                                    $finish(1);
                                end
                                StopToken expected_st = (recv_ctr + 1 == num_tiles) ? 3 : ((recv_ctr % 4 == 3) ? 2 : 0);
                                TileSt expected_tst = (recv_ctr + 1 == num_tiles) ? 2 : ((recv_ctr % 4 == 3) ? 1 : 0);
                                if (st != expected_st || tst != expected_tst) begin
                                    $display("FAIL: passthrough changed boundaries at tile %0d: st=%0d t_st=%0d expected %0d/%0d", recv_ctr, st, tst, expected_st, expected_tst);
                                    $finish(1);
                                end
                                recv_ctr <= recv_ctr + 1;
                                $display("[%0t] received tile %0d", $time, got);
                            end
                        endaction
                    endseq
            endpar
            action
                if (recv_ctr == num_tiles && saw_end)
                    $display("PASS: passthrough streamed %0d tiles in order with end token", num_tiles);
                else begin
                    $display("FAIL: recv_ctr=%0d saw_end=%0d", recv_ctr, saw_end);
                    $finish(1);
                end
            endaction
        endseq
    );
endmodule
