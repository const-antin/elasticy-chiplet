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

// Blocking bufferize test (GH issue #8): sentinel-rank release-on-end-token.
//
// A bufferize configured with the sentinel rank (rank == maxBound of the
// StopToken field, see isReleaseOnEndTokenRank) must buffer the ENTIRE input
// stream -- regardless of any stop-token boundaries -- and release it as a
// single chunk only once the data-input end token has arrived
// (bufferize(r=inf) semantics).
//
// Checked properties, per stream:
//   1. Blocking: with every tile except the end-token tile delivered, NOTHING
//      comes out (no data tiles, no ref token) for an extended settle window.
//   2. Release: after the end-token tile, exactly one ref token is emitted and
//      the full stream drains in order with every tile's stop level and the
//      final end token preserved bit-for-bit.
//   3. Reset: a second back-to-back stream through the same unit behaves
//      identically (chunk state fully rearms after the dealloc'ing read).
//
// The end token is a STANDALONE Tag_EndToken message trailing the last tile, not
// a field on it, so release fires on EITHER trigger: a max-rank stop token
// (st >= rank, which for the sentinel rank means st == maxBound) or the trailing
// end token. The three streams below cover end-token-only, max-rank-only, and
// both-at-once (which must still release exactly once).
//
// The stream is 2 blocks x 3 rows x 4 tiles = 24 tiles (spans several sets, so
// cross-set links are exercised), with sts 0 / 1 (row) / 2 (block) / 3 (stream).
// Note a NON-sentinel bufferize at any rank <= 3 would release at every
// matching boundary, and at rank > 3 would never release at all (no st ever
// reaches it); only the sentinel mode releases exactly once, on the end token.
module mkPMUReleaseOnEndTokenTest(Test);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) fifos_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkFIFOF);

    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let memory_unit <- mkMemoryUnit(fifos_in, fifos_out, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        memory_unit.offchip_read_credit_grant(True);
        memory_unit.offchip_write_credit_grant(True);
    endrule

    UInt#(32) tiles_per_stream = 24;   // 2 blocks x 3 rows x 4 tiles

    // maxRankClose: the final tile carries the sentinel stop level, so the chunk
    // closes in band without any end token.
    function StopToken expStFor(Bool maxRankClose, UInt#(32) i);
        if (i == 23)           return maxRankClose ? maxBound : 3;  // stream terminator
        else if (i % 12 == 11) return 2;  // block boundary
        else if (i % 4 == 3)   return 1;  // row boundary
        else                   return 0;
    endfunction

    // Data payload: stream base + index, so cross-stream mixups are caught.
    function Tile expData(UInt#(32) base, UInt#(32) i) = extend(pack(base + i));

    Reg#(UInt#(32)) gen_idx    <- mkReg(0);
    Reg#(UInt#(32)) recv_total <- mkReg(0);   // cumulative across both streams
    Reg#(UInt#(32)) tok_total  <- mkReg(0);   // ref tokens seen (loopback count)
    Reg#(UInt#(32)) data_et_total <- mkReg(0);  // trailing end tokens on data_out
    Reg#(UInt#(32)) ref_et_total  <- mkReg(0);  // trailing end tokens on token_out
    Reg#(UInt#(32)) settle     <- mkReg(0);
    Reg#(UInt#(32)) watchdog   <- mkReg(0);
    Reg#(Bool)      failed     <- mkReg(False);

    rule tick;
        watchdog <= watchdog + 1;
        if (watchdog > 200000) begin
            $display("FAIL: TIMEOUT after %0d cycles (recv_total=%0d tok_total=%0d)",
                     watchdog, recv_total, tok_total);
            $finish(1);
        end
    endrule

    // Match s72 exactly: data enters on physical port 1 and refs emerge on that
    // same physical port; the fabric loops them back into token input port 0.
    // Everything on the token output is looped back, including the standalone
    // end marker (the read side needs it to produce its own marker on the data
    // output), but only real refs count toward tok_total.
    rule tok_loopback;
        ChannelMessage tk = unpack(fifos_out[1].first);
        fifos_out[1].deq;
        if (tk.body matches tagged Tag_EndToken) begin
            ref_et_total <= ref_et_total + 1;
            $display("[%0t] ref END TOKEN #%0d looped back", $time, ref_et_total + 1);
        end else begin
            tok_total <= tok_total + 1;
            $display("[%0t] ref token %0d looped back: ", $time, tok_total, fshow(tk));
        end
        fifos_in[0].enq(pack(tk));
    endrule

    // Consumer: every data tile must match the expected payload and stop level
    // exactly, in order; end of stream arrives as its own message afterwards.
    rule consume;
        ChannelMessage cm = unpack(fifos_out[0].first);
        fifos_out[0].deq;

        if (cm.body matches tagged Tag_EndToken) begin
            data_et_total <= data_et_total + 1;
            $display("[%0t] received DATA END TOKEN #%0d (after %0d tiles)",
                     $time, data_et_total + 1, recv_total);
            // A trailing end token must arrive only after a whole stream drained.
            if (recv_total % tiles_per_stream != 0) begin
                $display("FAIL: data end token arrived mid-stream (recv_total=%0d)", recv_total);
                failed <= True;
            end
        end else begin
            let {data, st, tst} = cm.body.Tag_Data;
            Tile got = data.Tag_Tile;

            UInt#(32) i      = recv_total % tiles_per_stream;
            UInt#(32) sidx   = recv_total / tiles_per_stream;
            UInt#(32) base   = sidx * 100;
            // Streams 2 and 3 (index 1 and 2) close on a max-rank stop token.
            Bool maxRank     = (sidx != 0);
            Tile      exp_d  = expData(base, i);
            StopToken exp_st = expStFor(maxRank, i);

            if (got != exp_d)
                $display("FAIL: tile %0d data mismatch: got %0d expected %0d", recv_total, got, exp_d);
            if (st != exp_st)
                $display("FAIL: tile %0d st mismatch: got %0d expected %0d", recv_total, st, exp_st);
            if (got != exp_d || st != exp_st)
                failed <= True;
            recv_total <= recv_total + 1;
            $display("[%0t] received tile %0d: data=%0d st=%0d", $time, recv_total, got, st);
        end
    endrule

    let my_gpid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    function Action sendTile(Bool maxRankClose, UInt#(32) base, UInt#(32) i);
        return (action
            let x = tuple3(tagged Tag_Tile expData(base, i), expStFor(maxRankClose, i), 0);
            fifos_in[1].enq(pack(ChannelMessage { body: tagged Tag_Data x, id: my_gpid }));
        endaction);
    endfunction

    // The trailing end-of-stream beat: its own message, after the last tile.
    function Action sendEndToken();
        return (action
            fifos_in[1].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: my_gpid }));
        endaction);
    endfunction

    mkAutoFSM(
        seq
            action
                let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                    rank: maxBound,                // sentinel: release on end token
                    data_input_idx: 1,
                    token_input_idx: 0,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 5,
                    evict_priority: tagged Invalid,
                    accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
                    parallel: tagged Invalid,
                    accum_reduces_t_st_level: False,
                    token_promotes_t_st_level: False,
                    passthrough: False
                });
                $display("config result: ", fshow(x));
            endaction

            // ---- Stream 1 (base 0): closes on the TRAILING END TOKEN only ----
            // Final tile carries st=3, well below the sentinel rank, so nothing but
            // the end token can release this chunk.
            gen_idx <= 0;
            while (gen_idx < tiles_per_stream)
                seq
                    action
                        sendTile(False, 0, gen_idx);
                        gen_idx <= gen_idx + 1;
                    endaction
                endseq
            // Settle: the WHOLE stream is in but the end token is not. Nothing may leak.
            settle <= 0;
            while (settle < 2000)
                settle <= settle + 1;
            action
                if (recv_total != 0 || tok_total != 0) begin
                    $display("FAIL: stream 1 released early: recv=%0d tok=%0d before end token",
                             recv_total, tok_total);
                    $finish(1);
                end
                $display("[%0t] stream 1 blocking check passed (nothing released)", $time);
            endaction
            sendEndToken();
            while (recv_total < tiles_per_stream)
                noAction;
            while (data_et_total < 1)
                noAction;
            action
                $display("[%0t] stream 1 drained: %0d tiles, %0d token, %0d data ET, %0d ref ET",
                         $time, recv_total, tok_total, data_et_total, ref_et_total);
                if (tok_total != 1) begin
                    $display("FAIL: stream 1 expected exactly 1 ref token, got %0d", tok_total);
                    $finish(1);
                end
            endaction

            // ---- Stream 2 (base 100): closes on a MAX-RANK STOP TOKEN only ----
            // No end token is sent at all. Release must still happen, in band, off
            // st == maxBound -- this is the arm the old code discarded by overwriting
            // se wholesale with the end-token bit.
            gen_idx <= 0;
            while (gen_idx < tiles_per_stream - 1)
                seq
                    action
                        sendTile(True, 100, gen_idx);
                        gen_idx <= gen_idx + 1;
                    endaction
                endseq
            settle <= 0;
            while (settle < 2000)
                settle <= settle + 1;
            action
                if (recv_total != tiles_per_stream) begin
                    $display("FAIL: stream 2 released early: recv=%0d before max-rank terminator",
                             recv_total);
                    $finish(1);
                end
                $display("[%0t] stream 2 blocking check passed (nothing released)", $time);
            endaction
            // The max-rank terminator alone must release the chunk.
            sendTile(True, 100, tiles_per_stream - 1);
            while (recv_total < 2 * tiles_per_stream)
                noAction;
            action
                $display("[%0t] stream 2 drained on max-rank stop token: %0d tiles, %0d tokens",
                         $time, recv_total, tok_total);
                if (tok_total != 2) begin
                    $display("FAIL: stream 2 expected a 2nd ref token, got %0d", tok_total);
                    $finish(1);
                end
                // No end token went in, so none may come out.
                if (data_et_total != 1) begin
                    $display("FAIL: stream 2 emitted a data end token it was never sent (%0d)",
                             data_et_total);
                    $finish(1);
                end
            endaction

            // ---- Stream 3 (base 200): BOTH triggers -- must release exactly once ----
            gen_idx <= 0;
            while (gen_idx < tiles_per_stream)
                seq
                    action
                        sendTile(True, 200, gen_idx);
                        gen_idx <= gen_idx + 1;
                    endaction
                endseq
            // The max-rank terminator already closed it; the end token follows.
            sendEndToken();
            while (recv_total < 3 * tiles_per_stream)
                noAction;
            while (data_et_total < 2)
                noAction;
            // Settle so a spurious second release would show up.
            settle <= 0;
            while (settle < 3000)
                settle <= settle + 1;

            action
                if (!failed && recv_total == 3 * tiles_per_stream
                    && tok_total == 3 && data_et_total == 2)
                    $display("PASS: release_on_end_token released %0d-tile streams exactly once via end token, max-rank stop token, and both (tiles=%0d refs=%0d data_et=%0d ref_et=%0d)",
                             tiles_per_stream, recv_total, tok_total, data_et_total, ref_et_total);
                else begin
                    $display("FAIL: failed=%0d recv_total=%0d (want %0d) tok_total=%0d (want 3) data_et=%0d (want 2) ref_et=%0d",
                             failed, recv_total, 3 * tiles_per_stream, tok_total, data_et_total, ref_et_total);
                    $finish(1);
                end
            endaction
        endseq
    );
endmodule
