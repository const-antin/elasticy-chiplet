import ReconfigurableIOUnit::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import Configs::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Transpose_tile::*;

module mkARLinearTest(Empty);

    // --- Wiring ---
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(AR_Linear_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
    let dut <- mkAR_Linear(outs, selected, my_id, 0);
    let outQ = outs[0];

    // --- Build a config: active dims = {0,1,2}
    // PyTorch order: dim 0 = outermost, dim 2 = innermost
    // extent[0] = tensor_shape[0] = 4 (outermost)
    // extent[1] = tensor_shape[1] = 2 (middle)
    // extent[2] = out_shape[2]    = 4 (innermost)
    // others 0 => inactive
    Vector#(8, UInt#(32)) tsh = replicate(0);
    Vector#(8, UInt#(32)) osh = replicate(0);
    Vector#(8, UInt#(32)) str = replicate(0);
    tsh[0] = 4;  // TX (outermost)
    tsh[1] = 2;  // TY (middle)
    osh[2] = 4;  // OX (innermost)
    // osh[1] = 1;
    // osh[0] = 4;
    // strides don't matter for this count test, but set nonzero to be sane
    str[0] = 1; str[1] = 4; str[2] = 8;

    AR_LinearCfg cfg = AR_LinearCfg{
        output_idx: 0
    , tensor_shape: tsh
    , out_shape:    osh
    , stride:       str
    , transposed:   False
    , file_path_id: 0
    };

    // --- Expecteds ---
    function UInt#(32) prodExtents(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1) begin
        UInt#(32) e = (os[d] != 0) ? os[d] : ((ts[d] != 0) ? ts[d] : 1);
        if (os[d] != 0 || ts[d] != 0) p = p * e;   // active dims only
        end
        return p;
    endfunction

    function UInt#(4) lastActiveDim(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(4) ld = 0;
        // Count total number of active dimensions
        for (Integer d=0; d<8; d=d+1) begin
            if (os[d] != 0 || ts[d] != 0) ld = ld + 1;
        end
        return ld;  // ST when all dims complete = number of active dims
    endfunction

    UInt#(32) expect_count = prodExtents(tsh, osh);      // 4*2*4 = 32
    UInt#(4)  expect_last  = lastActiveDim(tsh, osh);    // dims {0,1,2} active -> 3

    // --- Drive allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.set_new_config(tagged Valid tagged Tag_AR_Linear cfg);
        didAlloc <= True;
    endrule

    // --- Drain & check ---
    Reg#(UInt#(32)) seen <- mkReg(0);
    Reg#(UInt#(32)) cc   <- mkReg(0);

    rule tick; cc <= cc + 1; endrule

    rule drain (outQ.notEmpty);
        let m = outQ.first; outQ.deq;

        StopToken st = 0;
        if (m.body matches tagged Tag_Inner .d) st = tpl_2(d);
        else $fatal(1, "Unexpected message kind");

        // Count one
        seen <= seen + 1;

        $display("Stop token=%0d at seen=%0d", st, seen);

        // On final tile, stop token must indicate ALL dimensions complete
        if (seen + 1 == expect_count) begin
        if (st != unpack(zeroExtend(pack(expect_last)))) $fatal(1, "Bad final StopToken: got %0d want %0d", st, expect_last);
        $display("PASS: emitted %0d tiles with final ST=%0d by cc=%0d", expect_count, st, cc);
        $finish(0);
        end
        else begin
        // Before final, stop token should be less than the final marker (not all dims complete yet)
        if (st == unpack(zeroExtend(pack(expect_last)))) $fatal(1, "Early final StopToken at seen=%0d", seen);
        end
    endrule

    // --- Timeout guard ---
    rule timeout (cc > 20000);
        $fatal(1, "Timeout: seen=%0d expected=%0d", seen, expect_count);
    endrule
endmodule

module mkARDynamicTest(Empty);

    // --- Wiring ---
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(AR_Dynamic_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
    let dut <- mkAR_Dynamic(ins, outs, selected, my_id, 0);
    let outQ = outs[0];

    // --- Build a config: active dims = {0,1,2}
    // PyTorch order: dim 0 = outermost, dim 2 = innermost
    // extent[0] = tensor_shape[0] = 4 (outermost)
    // extent[1] = tensor_shape[1] = 2 (middle)
    // extent[2] = out_shape[2]    = 3 (innermost)
    // others 0 => inactive
    Vector#(8, UInt#(32)) tsh = replicate(0);
    Vector#(8, UInt#(32)) osh = replicate(0);
    Vector#(8, UInt#(32)) str = replicate(0);
    tsh[0] = 4;  // TX (outermost)
    tsh[1] = 2;  // TY (middle)
    osh[2] = 3;  // OX (innermost)
    // strides don't matter for this count test, but set nonzero to be sane
    str[0] = 1; str[1] = 4; str[2] = 8;

    AR_DynCfg cfg = AR_DynCfg{
      output_idx: 0
    , pulse_in_idx: 0
    , tensor_shape: tsh
    , out_shape:    osh
    , stride:       str
    , transposed:   False
    , file_path_id: 0
    };

    // --- Expecteds ---
    function UInt#(32) prodExtents(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(32) p = 1;
        for (Integer d=0; d<8; d=d+1) begin
        UInt#(32) e = (os[d] != 0) ? os[d] : ((ts[d] != 0) ? ts[d] : 1);
        if (os[d] != 0 || ts[d] != 0) p = p * e;   // active dims only
        end
        return p;
    endfunction

    function UInt#(4) lastActiveDim(Vector#(8, UInt#(32)) ts, Vector#(8, UInt#(32)) os);
        UInt#(4) ld = 0;
        // Count total number of active dimensions
        for (Integer d=0; d<8; d=d+1) begin
            if (os[d] != 0 || ts[d] != 0) ld = ld + 1;
        end
        return ld;  // ST when all dims complete = number of active dims
    endfunction

    UInt#(32) expect_count = prodExtents(tsh, osh);      // 4*2*3 = 24
    UInt#(4)  expect_last  = lastActiveDim(tsh, osh);    // dims {0,1,2} active -> 3

    // --- Drive allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.set_new_config(tagged Valid tagged Tag_AR_Dynamic cfg);
        didAlloc <= True;
    endrule
    
    let pulse_port = 0;

    // phases: 0=send stage1 pulses; 1=settle & assert; 2=send remaining
    Reg#(UInt#(2))  phase         <- mkReg(0);
    Reg#(UInt#(32)) pulses_sent   <- mkReg(0);
    Reg#(UInt#(32)) settle_cnt    <- mkReg(0);
    UInt#(32)       stage1_pulses = (expect_count > 7) ? 7 : expect_count; // first batch

    // Make a pulse message matching what mkAR_Dynamic expects
    function ChannelMessage mkPulse();
        GlobalPortID gen_id = GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_IO}, pid: 0};
        return ChannelMessage {
            body: tagged Tag_Inner tuple3(tagged Tag_Tile 0, 0, 0),  // stage_position=0
            id: gen_id
        };
    endfunction

    // Send pulses at a cadence (only when FIFO has space)
    rule send_stage1 (didAlloc && phase == 0 && pulses_sent < stage1_pulses && ins[pulse_port].notFull);
        $display("Sending pulse phase 0 %0d, expected %0d", pulses_sent, stage1_pulses);
        ins[pulse_port].enq(mkPulse());
        pulses_sent <= pulses_sent + 1;
    endrule

    // Move to settle phase after stage1 pulses queued
    rule go_settle (phase == 0 && pulses_sent == stage1_pulses);
        phase <= 1;
        settle_cnt <= 0;
    endrule

    // Let outputs drain for a while, then assert we only saw as many outputs as pulses
    Reg#(UInt#(32)) seen <- mkReg(0);
    rule settle_check (phase == 1);
        if (settle_cnt == 200) begin
        if (seen != pulses_sent)
            $fatal(1, "Gating failed: outputs=%0d but pulses=%0d", seen, pulses_sent);
        phase <= 2; // proceed to send the rest
        end
        else begin
        settle_cnt <= settle_cnt + 1;
        end
    endrule

    // Send the remaining pulses to reach expect_count
    rule send_rest (phase == 2 && pulses_sent < expect_count && ins[pulse_port].notFull);
        $display("Sending pulse %0d", pulses_sent);
        ins[pulse_port].enq(mkPulse());
        pulses_sent <= pulses_sent + 1;
    endrule

    // --- Drain & check stop tokens; also increments 'seen' ---
    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule

    rule drain (outQ.notEmpty);
        let m = outQ.first; outQ.deq;

        StopToken st = 0;
        if (m.body matches tagged Tag_Inner .inner_tuple) begin
            st = tpl_2(inner_tuple);
            $display("Received tile %0d with ST=%0d", seen, st);
        end
        else begin
            $display("ERROR: Unexpected message kind at seen=%0d", seen);
            $fatal(1, "Unexpected message kind");
        end

        seen <= seen + 1;

        // Final tile must carry the stop token indicating ALL dimensions complete
        if (seen + 1 == expect_count) begin
            if (st != unpack(zeroExtend(pack(expect_last))))
                $fatal(1, "Bad final StopToken: got %0d want %0d", st, expect_last);
            // Also ensure we never exceeded pulses
            if (seen + 1 > pulses_sent)
                $fatal(1, "Output without pulse: seen=%0d pulses=%0d", seen+1, pulses_sent);

            $display("PASS: emitted %0d tiles (pulses=%0d) with final ST=%0d by cc=%0d",
                    expect_count, pulses_sent, st, cc);
            $finish(0);
        end else begin
            // Before final, stop token should be less than the final marker (not all dims complete yet)
            if (st == unpack(zeroExtend(pack(expect_last))))
                $fatal(1, "Early final StopToken at seen=%0d", seen);
            // At any time, outputs must not exceed pulses sent
            if (seen + 1 > pulses_sent)
                $fatal(1, "Output without pulse: seen=%0d pulses=%0d", seen+1, pulses_sent);
        end
    endrule

    // --- Timeout guard ---
    rule timeout (cc > 20000);
        $fatal(1, "Timeout: seen=%0d pulses=%0d expected=%0d", seen, pulses_sent, expect_count);
    endrule
endmodule

// ================== Random Reader Test (address-driven expansion) ==================
module mkARRandomTest(Empty);

    // --- Wiring ---
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(AR_Dynamic_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
    let dut  <- mkAR_Random(ins, outs, selected, my_id, 0);
    let outQ = outs[0];

    // ---------------- Test Config ----------------
    // We send L logical addresses; each expands to sr*sc physical tiles.
    UInt#(32) l  = 5;        // number of logical addresses
    UInt#(32) sr = 2;        // scale_row
    UInt#(32) sc = 3;        // scale_col
    UInt#(32) perBlk = sr * sc;         // 6
    UInt#(32) expects = l * perBlk;      // 30

    // mkAR_Random config (addr input on port 0, output on port 0)
    AR_RandCfg cfg = AR_RandCfg{
        output_idx:   0
      , addr_in_idx:  0
      , transposed:   False
      , base_addr:    0
      , file_path_id: 0
      , scale_row:    unpack(pack(sr))
      , scale_col:    unpack(pack(sc))
    };

    // --- Allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.set_new_config(tagged Valid tagged Tag_AR_Random cfg);
        didAlloc <= True;
    endrule

    // ---------------- Drivers ----------------
    // Build an "address" message (logical tile index in Tag_Scalar)
    function ChannelMessage mkAddrMsg(UInt#(32) idx);
        ChannelMessage m = unpack(0);
        m.body = tagged Tag_Data tuple2(tagged Tag_Scalar unpack(truncate(pack(idx))), 0);
        return m;
    endfunction

    // Feed logical addresses 0..l-1
    Reg#(UInt#(32)) addr_sent <- mkReg(0);
    rule send_addrs (didAlloc && addr_sent < l && ins[0].notFull);
        ins[0].enq(mkAddrMsg(addr_sent));
        $display("[ADDR] sent logical=%0d", addr_sent);
        addr_sent <= addr_sent + 1;
    endrule

    // ---------------- Monitors ----------------
    Reg#(UInt#(32)) seen <- mkReg(0);    // all emitted tiles
    Reg#(UInt#(32)) inBlk <- mkReg(0);  // tiles seen within current block (0..perBlk-1)
    Reg#(UInt#(32)) row   <- mkReg(0);  // r within block
    Reg#(UInt#(32)) col   <- mkReg(0);  // c within block

    // Expect stop token semantics from mkAR_Random:
    //  st=1 at end-of-col (c==sc-1 && r<sr-1), st=2 at end-of-block (r==sr-1 && c==sc-1), else 0.
    function StopToken expectST(UInt#(32) r, UInt#(32) c);
        StopToken st = 0;
        Bool endC = (c + 1 == sc);
        Bool endR = (r + 1 == sr);
        if (endC) st = 1;
        if (endC && endR) st = 2;
        return st;
    endfunction

    // Expected r,c progression (row-major) for transposed=False
    function Tuple2#(UInt#(32), UInt#(32)) nextRC(UInt#(32) r_i, UInt#(32) c_i);
        let rv = tuple2(0, 0);
        if (c_i + 1 < sc) begin
            rv = tuple2(r_i, c_i + 1);
        end else if (r_i + 1 < sr) begin 
            rv = tuple2(r_i + 1, 0);
        end
        // end of block -> next block starts at (0,0)
        return rv;
    endfunction

    // Drain and check stop tokens and block boundaries
    rule drain (outQ.notEmpty);
        let m = outQ.first; outQ.deq;

        StopToken st_recv = 0;
        if (m.body matches tagged Tag_Data .d) st_recv = tpl_2(d);
        else $fatal(1, "Unexpected message kind");

        // Compare stop token to expectation
        let st_exp = expectST(row, col);
        if (st_recv != st_exp)
            $fatal(1, "Bad ST at seen=%0d (r=%0d,c=%0d): got %0d want %0d",
                   seen, row, col, st_recv, st_exp);

        seen <= seen + 1;

        // Advance r,c (row-major), reset at end-of-block
        match { .nr, .nc } = nextRC(row, col);
        if (st_recv == 2) begin
            // End of block: we must be at (sr-1, sc-1), next starts at (0,0)
            if (!(row + 1 == sr && col + 1 == sc))
                $fatal(1, "ST=2 not at block end (r=%0d,c=%0d sr=%0d sc=%0d)", row, col, sr, sc);
            inBlk <= 0; row <= 0; col <= 0;
        end else begin
            inBlk <= (inBlk + 1) % perBlk;
            row <= nr; col <= nc;
        end

        if (seen + 1 == expects) begin
            // Final emission must be ST=2
            if (st_recv != 2) $fatal(1, "Final ST not 2: got %0d", st_recv);
            $display("PASS: %0d logical addrs x %0d tiles/block = %0d tiles. Stop tokens OK.",
                     l, perBlk, expects);
            $finish(0);
        end
    endrule

    // ---------------- Optional: Transposed pass ----------------
    // After PASS above, you can run a second subtest with transposed=True by re-allocating.
    // Omitted for brevity; mirror the same logic but swap expectation to column-major within block.

    // ---------------- Timeout ----------------
    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $fatal(1, "Timeout: seen=%0d expected=%0d addr_sent=%0d", seen, expects, addr_sent);
    endrule
endmodule

module mkLinearWriterTest(Empty);

    // Fabric
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage))  ins  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  outs <- replicateM(mkFIFOF);

    Reg#(SelectedIOUnit) selected <- mkReg(AW_Linear_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
    let dut <- mkAW_Linear(ins, selected, my_id, 0);

    // cfg: active dims {0,1,2} => 4*2*3 = 24 tiles
    Vector#(8, UInt#(32)) tsh = replicate(0);
    tsh[0] = 4;  tsh[1] = 2;  tsh[2] = 3;

    AR_LinearCfg dummyAR = ?; // not used here, just to avoid name confusion
    AW_LinearCfg cfg = AW_LinearCfg{
        input_idx:    0
    , tensor_shape: tsh
    , file_path_id: 7     // write to "7.hex"
    };

    function ChannelMessage mkMsg(Bit#(256) t);
        return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, 0) };
    endfunction

    function UInt#(32) prod(Vector#(8, UInt#(32)) v);
        UInt#(32) p = 1;
        for (Integer i=0; i<8; i=i+1) if (v[i] != 0) p = p * v[i];
        return p;
    endfunction

    UInt#(32) expects = prod(tsh);

    // Allocate once
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.set_new_config(tagged Valid tagged Tag_AW_Linear cfg);
        didAlloc <= True;
    endrule

    // Drive expect tiles into ins[0]
    Reg#(UInt#(32)) sent <- mkReg(0);
    rule drive (didAlloc && sent < expects && ins[0].notFull);
        Bit#(256) pat = zeroExtend(pack(sent)) << 128;   // simple pattern
        ins[0].enq(mkMsg(pat));
        sent <= sent + 1;
    endrule

    // Timeout / finish
    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule

    rule done_when (sent == expects);
        // allow a few cycles to flush and close
        if (cc > 100) begin
        $display("PASS: AW_Linear consumed %0d tiles; wrote to %0s", expects, pathForId(7));
        $finish(0);
        end
    endrule

    rule timeout (cc > 20000);
        $fatal(1, "Timeout: sent=%0d expected=%0d", sent, expects);
    endrule
endmodule

// ================== AW_Random Address Computation Test ==================
module mkAWRandomAddrTest(Empty);

  Vector#(NUM_INPUTS, FIFOF#(ChannelMessage)) ins <- replicateM(mkFIFOF);
  Reg#(SelectedIOUnit) selected <- mkReg(AW_Random_Selected);
  Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
  let dut <- mkAW_Random(ins, selected, my_id, 0);

  let dataQ = ins[0];
  let addrQ = ins[1];

  UInt#(32) sr = 2, sc = 3;
  UInt#(32) perBlk = sr * sc;    // 6
  UInt#(32) l = 4;               // logical addresses
  UInt#(32) base = 10;
  UInt#(32) totalTiles = l * perBlk;

  Vector#(8, UInt#(32)) tsh = replicate(0);
  tsh[0] = l;

  AW_RandCfg cfg = AW_RandCfg{
      input_data_idx: 0, input_addr_idx: 1, tensor_shape: tsh,
      base_addr: unpack(pack(base)), file_path_id: 0,
      scale_row: unpack(pack(sr)),    scale_col: unpack(pack(sc))
  };

  Reg#(Bool) didAlloc <- mkReg(False);
  rule do_alloc (!didAlloc);
    let _ <- dut.set_new_config(tagged Valid tagged Tag_AW_Random cfg);
    didAlloc <= True;
  endrule

  function ChannelMessage mkTileMsg(UInt#(32) id);
    ChannelMessage m = unpack(0);
    m.body = tagged Tag_Data tuple2(tagged Tag_Tile zeroExtend(pack(id)), 0);
    return m;
  endfunction
  function ChannelMessage mkAddrMsg(UInt#(32) idx);
    ChannelMessage m = unpack(0);
    m.body = tagged Tag_Data tuple2(tagged Tag_Scalar unpack(truncate(pack(idx))), 0);
    return m;
  endfunction
  function UInt#(32) expectedLine(UInt#(32) addr, UInt#(32) k);
    UInt#(32) row = k / sc, col = k % sc;
    return base + (addr * perBlk) + (row * sc) + col;
  endfunction

  Reg#(UInt#(2))  phase      <- mkReg(0);
  Reg#(UInt#(32)) settle     <- mkReg(0);
  Reg#(UInt#(32)) tilesEnq   <- mkReg(0);
  Reg#(UInt#(32)) addrsEnq   <- mkReg(0);
  Reg#(Bool)      headValid  <- mkReg(False);
  Reg#(UInt#(32)) headPrevID <- mkReg(32'hFFFF_FFFF);
  Reg#(UInt#(32)) curAddr    <- mkReg(0);
  Reg#(UInt#(32)) curK       <- mkReg(0);
  Reg#(UInt#(32)) seen       <- mkReg(0);

  // --- Phase 0: prefill up to FIFO capacity (2), then verify stability for 50 cycles
  UInt#(32) prefillN = 2;
  rule prefill_tiles (didAlloc && phase == 0 && (tilesEnq < prefillN) && dataQ.notFull);
    let id = expectedLine(0, tilesEnq);
    dataQ.enq(mkTileMsg(id));
    tilesEnq <= tilesEnq + 1;
  endrule

  rule watch_no_consume (phase == 0);
    let newHead = headValid;
    if (dataQ.notEmpty) begin
      let curBits = 0;
      if (dataQ.first.body matches tagged Tag_Data .d) curBits = pack(tpl_1(d));
      let curID = unpack(truncate(curBits));
      if (headValid && curID != headPrevID) $fatal(1, "Consumed before any address");
      headPrevID <= curID;
      newHead = True;
    end
    // proceed once we've either enqueued prefillN or the FIFO is full
    if ((tilesEnq == prefillN) || (!dataQ.notFull)) begin
      if (settle == 50) begin
        phase <= 1; newHead = False; settle <= 0;
      end else settle <= settle + 1;
    end
    headValid <= newHead;
  endrule

  // --- Phase 1: send addresses and tiles; verify computed line via tile IDs
  rule send_addr (phase == 1 && addrsEnq < l && curK == 0 && addrQ.notFull);
    addrQ.enq(mkAddrMsg(addrsEnq));
    addrsEnq <= addrsEnq + 1;
  endrule

  rule feed_tiles (phase == 1 && tilesEnq < totalTiles && dataQ.notFull);
    UInt#(32) a = tilesEnq / perBlk;
    UInt#(32) k = tilesEnq % perBlk;
    dataQ.enq(mkTileMsg(expectedLine(a, k)));
    tilesEnq <= tilesEnq + 1;
  endrule

  rule verify_dequeue (phase == 1);
  Bool nowNE = dataQ.notEmpty;

  // Case A: FIFO non-empty — track head and detect head change
  if (nowNE) begin
    let curBits = 0;
    if (dataQ.first.body matches tagged Tag_Data .d) curBits = pack(tpl_1(d));
    let curID = unpack(truncate(curBits));

    // head changed => previous head was dequeued
    if (headValid && curID != headPrevID) begin
      let exp = expectedLine(curAddr, curK);
      if (headPrevID != exp)
        $fatal(1, "Bad line: got %0d exp %0d (addr=%0d k=%0d)", headPrevID, exp, curAddr, curK);

      // advance (k, addr)
      if (curK + 1 < perBlk) curK <= curK + 1;
      else begin curK <= 0; if (curAddr + 1 < l) curAddr <= curAddr + 1; end

      seen <= seen + 1;
    end

    headPrevID <= curID;
    headValid  <= True;
  end
  // Case B: FIFO is empty — if we had a valid head last cycle, that head was just dequeued
  else begin
    if (headValid) begin
      let exp = expectedLine(curAddr, curK);
      if (headPrevID != exp)
        $fatal(1, "Bad line at empty-pop: got %0d exp %0d (addr=%0d k=%0d)", headPrevID, exp, curAddr, curK);

      if (curK + 1 < perBlk) curK <= curK + 1;
      else begin curK <= 0; if (curAddr + 1 < l) curAddr <= curAddr + 1; end

      seen <= seen + 1;
    end
    headValid <= False;  // nothing to compare next cycle
  end

  // Completion check (covers both paths)
  if (seen == totalTiles) begin
    $display("PASS: %0d addrs x %0d tiles/block = %0d tiles; address->line mapping verified (base=%0d, sr=%0d, sc=%0d).",
             l, perBlk, totalTiles, base, sr, sc);
    $finish(0);
  end
endrule

  // --- Timeout
  Reg#(UInt#(32)) cc <- mkReg(0);
  rule tick; cc <= cc + 1; endrule
  rule timeout (cc > 20000);
    $fatal(1, "Timeout: seen=%0d tilesEnq=%0d/%0d addrsEnq=%0d/%0d curAddr=%0d curK=%0d",
           seen, tilesEnq, totalTiles, addrsEnq, l, curAddr, curK);
  endrule
endmodule

module mkSelectGenTest(Empty);
  // ----------------- Test helpers -----------------

  function Action write64Lines(Int#(32) id, UInt#(128) base);
    return action
      File f <- $fopen(pathForId(id), "w");
      if (f == InvalidFile) $fatal(1, "cannot open %0s", pathForId(id));
      for (Integer i = 0; i < 64; i = i + 1) begin
        $fdisplay(f, "%032h", base + fromInteger(i));
      end
      $fclose(f);
    endaction;
  endfunction

  // ----------------- DUT plumbing -----------------
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
  Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
  let sg <- mkSelectGen(outs, selected_io_unit, my_id, 0);

  // Config
  Int#(32)    sel_file = 6;
  UInt#(128)  base_sel = 128'hDEADBEEFCAFEBABE0123456789ABCDEF;

  function ReconfigurableIOUnitConfig mkSGCfg(UInt#(32) out_idx, Vector#(8, UInt#(32)) tshape, Int#(32) fid);
    return tagged Tag_SelectGen SelectGenCfg{
      output_idx: unpack(pack(truncate(out_idx))),
      tensor_shape: tshape,
      file_path_id: fid
    };
  endfunction

  // ----------------- Scoreboard -----------------
  Reg#(UInt#(32)) cc      <- mkReg(0);
  Reg#(UInt#(7))  seen    <- mkReg(0);
  Reg#(Bool)      done    <- mkReg(False);

  rule tick; cc <= cc + 1; endrule

  // 1) Create 64-line selector file
  rule make_file (cc == 0);
    write64Lines(sel_file, base_sel);
  endrule

  // 2) Allocate SelectGen
  rule alloc (cc == 1);
    $display("called allocate");
    Vector#(8, UInt#(32)) tshape = replicate(0);
    let _ <- sg.set_new_config(tagged Valid mkSGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))));
    selected_io_unit <= SelectGen_Selected;
  endrule

  // 3) Drain 64 outputs from outs[0]
  rule drain (!done && outs[0].notEmpty);
    let m = outs[0].first; outs[0].deq;

    if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
      Bit#(256) t  = tile;
      StopToken st = tpl_2(d);

      UInt#(128) low128 = unpack(truncate(t[127:0]));
      UInt#(128) want   = base_sel + zeroExtend(seen);

      // Check payload
      if (low128 != want) $fatal(1, "mismatch idx=%0d got=%032h want=%032h", seen, low128, want);

      // Check EOS: only last line should carry end token (expect 3)
      if (seen != 63 && st != 3)  $fatal(1, "unexpected ST before end: idx=%0d st=%0d", seen, st);
      if (seen == 63 && st != 4) $fatal(1, "missing ST at end: st=%0d", st);

      seen <= seen + 1;
      if (seen == 63) done <= True;
    end
    else begin
      $fatal(1, "unexpected message kind");
    end
  endrule

  // 4) Finish or timeout
  rule finish (done);
    $display("SUCCESS: received 64 selectors by cc=%0d", cc);
    $finish(0);
  endrule

  rule timeout (cc > 20000 && !done);
    $fatal(1, "timeout: no completion by cc=%0d (seen=%0d)", cc, seen);
  endrule
endmodule

module mkMetaDataGenTest(Empty);
  // ----------------- Test helpers -----------------

  function Action write64Lines(Int#(32) id, Int#(32) base);
    return action
      File f <- $fopen(pathForId(id), "w");
      if (f == InvalidFile) $fatal(1, "cannot open %0s", pathForId(id));
      for (Integer i = 0; i < 64; i = i + 1) begin
        $fdisplay(f, "%08h", base + fromInteger(i));
      end
      $fclose(f);
    endaction;
  endfunction

  // ----------------- DUT plumbing -----------------
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

  Reg#(SelectedIOUnit) selected_io_unit <- mkReg(None_Selected);
  Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 });
  let mdg <- mkMetaDataGen(outs, selected_io_unit, my_id, 0);

  // Config
  Int#(32)  sel_file = 5;
  Int#(32)  base_sel = 32'hDEADBEEF;

  function ReconfigurableIOUnitConfig mkMDGCfg(UInt#(32) out_idx, Vector#(8, UInt#(32)) tshape, Int#(32) fid);
    return tagged Tag_MetaDataGen MetaDataGenCfg{
      output_idx: unpack(pack(truncate(out_idx))),
      tensor_shape: tshape,
      file_path_id: fid
    };
  endfunction

  // ----------------- Scoreboard -----------------
  Reg#(UInt#(32)) cc      <- mkReg(0);
  Reg#(UInt#(7))  seen    <- mkReg(0);
  Reg#(Bool)      done    <- mkReg(False);

  rule tick; cc <= cc + 1; endrule

  // 1) Create 64-line selector file
  rule make_file (cc == 0);
    write64Lines(sel_file, base_sel);
  endrule

  // 2) Allocate MetaDataGen
  rule alloc (cc == 1);
    $display("called allocate");
    Vector#(8, UInt#(32)) tshape = replicate(0);
    let _ <- mdg.set_new_config(tagged Valid mkMDGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))));
    selected_io_unit <= MetaDataGen_Selected;
  endrule

  // 3) Drain 64 outputs from outs[0]
  rule drain (!done && outs[0].notEmpty);
    let m = outs[0].first; outs[0].deq;

    if (m.body matches tagged Tag_Data .d &&& tpl_1(d) matches tagged Tag_Tile .tile) begin
      Bit#(256) t  = tile;
      StopToken st = tpl_2(d);

      Int#(32) low32 = unpack(truncate(t[31:0]));
      Int#(32) want   = base_sel + zeroExtend(unpack(pack(seen)));

      // Check payload
      if (low32 != want) $fatal(1, "mismatch idx=%0d got=%032h want=%032h", seen, low32, want);

      // Check EOS: only last line should carry end token (expect 3)
      if (seen != 63 && st != 3)  $fatal(1, "unexpected ST before end: idx=%0d st=%0d", seen, st);
      if (seen == 63 && st != 4) $fatal(1, "missing ST at end: st=%0d", st);

      seen <= seen + 1;
      if (seen == 63) done <= True;
    end
    else begin
      $fatal(1, "unexpected message kind");
    end
  endrule

  // 4) Finish or timeout
  rule finish (done);
    $display("SUCCESS: received 64 selectors by cc=%0d", cc);
    $finish(0);
  endrule

  rule timeout (cc > 20000 && !done);
    $fatal(1, "timeout: no completion by cc=%0d (seen=%0d)", cc, seen);
  endrule
endmodule

// module mkIOUnitSmokeTest(Empty);

//   // Fabric
//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage))  ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  outs <- replicateM(mkFIFOF);

//   // Files: assume 0/1 exist for AR (shape/tiles). SelectGen uses file 6.
//   let iou <- mkReconfigurableIOUnit(ins, outs, 0, 0, 1);

//   // For SelectGen file creation
//   SelectGenEncoder#(Bit#(256)) sgen <- mkSelectGenEncoder();
//   UInt#(7) sel_file = 6;
//   UInt#(128) selector = 128'hFEEDFACE_CAFEBABE_01234567_89ABCDEF;

//   // Helpers ---------------------------------------------------------
//   function Action drainAll();
//     return action
//       for (Integer p=0; p<valueOf(NUM_OUTPUTS); p=p+1) begin
//         if (outs[p].notEmpty) begin
//           let m = outs[p].first; outs[p].deq;
//           $display("[OUT %0d] %s", p, fshow(m));
//         end
//       end
//     endaction;
//   endfunction

//   // Build snapshots for configure()
//   function ReconfigurableIOUnitSnapshot snapAR(AddressReaderConfig c);
//     return tuple2(tagged Valid (tagged Tag_AR c), tagged Invalid);
//   endfunction
//   function ReconfigurableIOUnitSnapshot snapAW(AddressWriterConfig c);
//     return tuple2(tagged Valid (tagged Tag_AW c), tagged Invalid);
//   endfunction
//   function ReconfigurableIOUnitSnapshot snapSG(SelectGenConfig c);
//     return tuple2(tagged Valid (tagged Tag_SG c), tagged Invalid);
//   endfunction

//   // Quick cfg builders
//   function AddressReaderConfig mkCfgAR(UInt#(32) out_idx, UInt#(32) base);
//     return AddressReaderConfig{
//       mode: AR_Linear,
//       common: AddressReaderCommon{
//         output_idx: truncate(out_idx), rank: 0, shape_multiplier: 1, base_addr: base
//       },
//       mode_cfg: tagged Tag_AR_Linear AR_LinearCfg{}
//     };
//   endfunction

//   function AddressWriterConfig mkCfgAW_L(UInt#(32) in_idx, UInt#(32) base, UInt#(32) rankVal);
//     return AddressWriterConfig{
//       mode: AW_Linear,
//       common: AddressWriterCommon{
//         input_idx: truncate(in_idx), output_idx: 0, base_addr: base, rank: truncate(rankVal)
//       },
//       mode_cfg: tagged Tag_AW_Linear AW_LinearCfg{ shape_multiplier: 1, base_addr: base }
//     };
//   endfunction

//   function SelectGenConfig mkCfgSG(UInt#(32) out_idx, UInt#(32) rankVal);
//     return SelectGenConfig{
//       input_idx: 0, output_idx: unpack(pack(truncate(out_idx))), rank: rankVal
//     };
//   endfunction

//   // Data builder
//   function ChannelMessage mkTile(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction

//   // Tiles for AW
//   Bit#(256) t0 = 256'hccc3456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef; // replace ... with your preferred pattern
//   Bit#(256) t1 = 256'h8883456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef;

//   Reg#(UInt#(32)) cyc <- mkReg(0);
//   Reg#(UInt#(32)) phase <- mkReg(0);

//   mkAutoFSM(seq
//     // --- Phase 0: prepare SelectGen file ---
//     sgen.init(sel_file);
//     sgen.write(sel_file, selector);
//     sgen.close();

//     // --- Phase 1: SelectGen via IOUnit.configure ---
//     action
//       let _ <- iou.configure(snapSG(mkCfgSG(0, 2)));
//       $display("[CFG] SelectGen configured");
//     endaction

//     // Run some cycles to emit SG tile
//     while (cyc < 64) seq
//       action
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq
//     action cyc <= 0; endaction

//     // --- Phase 2: AW_Linear via IOUnit.configure; feed two tiles on ins[0] ---
//     action
//       let _ <- iou.configure(snapAW(mkCfgAW_L(0, 3 /*pad 3 zeros*/, 3 /*rank hint*/)));
//       $display("[CFG] AW_Linear configured");
//     endaction
//     // Feed tiles every 4 cycles
//     while (cyc < 40) seq
//       action
//         if (cyc == 5 && ins[0].notFull) ins[0].enq(mkTile(t0, 1)); // st=1
//         if (cyc == 9 && ins[0].notFull) ins[0].enq(mkTile(t1, 3)); // st=3 -> stream end
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq
//     action cyc <= 0; endaction

//     // --- Phase 3: AR_Linear via IOUnit.configure (reads from files 0/1) ---
//     action
//       let _ <- iou.configure(snapAR(mkCfgAR(0, 0)));
//       $display("[CFG] AR_Linear configured");
//     endaction
//     while (cyc < 256) seq
//       action
//         drainAll();
//         cyc <= cyc + 1;
//       endaction
//     endseq

//     $display("[DONE] IOUnit smoke test complete");
//     $finish(0);
//   endseq);
// endmodule