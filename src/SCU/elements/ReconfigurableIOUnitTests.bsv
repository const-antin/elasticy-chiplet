import ReconfigurableIOUnit::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import InputAdapter::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;
import IOHelper::*;
import SelectGenHelper::*;
import MetaDataGenHelper::*;
import Transpose_tile::*;

module mkARLinearTest(Empty);

    // --- Wiring ---
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);
    Reg#(SelectedIOUnit) selected <- mkReg(AR_Linear_Selected);
    let dut <- mkAR_Linear(outs, selected);
    let outQ = outs[0];

    // --- Build a config: active dims = {0,1,2}
    // extent[0] = tensor_shape[0] = 4
    // extent[1] = tensor_shape[1] = 2
    // extent[2] = out_shape[2]    = 3
    // others 0 => inactive
    Vector#(8, UInt#(32)) tsh = replicate(0);
    Vector#(8, UInt#(32)) osh = replicate(0);
    Vector#(8, UInt#(32)) str = replicate(0);
    tsh[0] = 4;  // TX
    tsh[1] = 2;  // TY
    osh[2] = 3;  // OX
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
        for (Integer d=0; d<8; d=d+1)
        if (os[d] != 0 || ts[d] != 0) ld = fromInteger(d+1);
        return ld;
    endfunction

    UInt#(32) expect_count = prodExtents(tsh, osh);      // 4*2*3 = 24
    UInt#(4)  expect_last  = lastActiveDim(tsh, osh);    // dims {0,1,2} -> 3

    // --- Drive allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.allocate(tuple2(tagged Valid tagged Tag_AR_Linear cfg, tagged Invalid));
        didAlloc <= True;
    endrule

    // --- Drain & check ---
    Reg#(UInt#(32)) seen <- mkReg(0);
    Reg#(UInt#(32)) cc   <- mkReg(0);

    rule tick; cc <= cc + 1; endrule

    rule drain (outQ.notEmpty);
        let m = outQ.first; outQ.deq;

        StopToken st = 0;
        if (m.body matches tagged Tag_Data .d) st = tpl_2(d);
        else $fatal(1, "Unexpected message kind");

        // Count one
        seen <= seen + 1;

        // On final, stop token must match expect_last
        if (seen + 1 == expect_count) begin
        if (st != unpack(zeroExtend(pack(expect_last)))) $fatal(1, "Bad final StopToken: got %0d want %0d", st, expect_last);
        $display("PASS: emitted %0d tiles with final ST=%0d by cc=%0d", expect_count, st, cc);
        $finish(0);
        end
        else begin
        // Before final, stop token must not be the last-dim marker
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
    let dut <- mkAR_Dynamic(ins, outs, selected);
    let outQ = outs[0];

    // --- Build a config: active dims = {0,1,2}
    // extent[0] = tensor_shape[0] = 4
    // extent[1] = tensor_shape[1] = 2
    // extent[2] = out_shape[2]    = 3
    // others 0 => inactive
    Vector#(8, UInt#(32)) tsh = replicate(0);
    Vector#(8, UInt#(32)) osh = replicate(0);
    Vector#(8, UInt#(32)) str = replicate(0);
    tsh[0] = 4;  // TX
    tsh[1] = 2;  // TY
    osh[2] = 3;  // OX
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
        for (Integer d=0; d<8; d=d+1)
        if (os[d] != 0 || ts[d] != 0) ld = fromInteger(d+1);
        return ld;
    endfunction

    UInt#(32) expect_count = prodExtents(tsh, osh);      // 4*2*3 = 24
    UInt#(4)  expect_last  = lastActiveDim(tsh, osh);    // dims {0,1,2} -> 3

    // --- Drive allocate once (cfg=Valid, state=Invalid) ---
    Reg#(Bool) didAlloc <- mkReg(False);
    rule do_alloc (!didAlloc);
        let _ <- dut.allocate(tuple2(tagged Valid tagged Tag_AR_Dynamic cfg, tagged Invalid));
        didAlloc <= True;
    endrule
    
    let pulse_port = 0;

    // phases: 0=send stage1 pulses; 1=settle & assert; 2=send remaining
    Reg#(UInt#(2))  phase         <- mkReg(0);
    Reg#(UInt#(32)) pulses_sent   <- mkReg(0);
    Reg#(UInt#(32)) settle_cnt    <- mkReg(0);
    UInt#(32)       stage1_pulses = (expect_count > 7) ? 7 : expect_count; // first batch

    // Make any "pulse" message (payload ignored by mkAR_Dynamic)
    function ChannelMessage mkPulse(); return unpack(0); endfunction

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
        if (m.body matches tagged Tag_Data .d) st = tpl_2(d);
        else $fatal(1, "Unexpected message kind");

        seen <= seen + 1;

        // Final tile must carry last-dim stop token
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
            // Before final, must not be the last-dim marker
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

// module mkRandomReaderTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   let reader <- mkAR_Random(ins, outs, 0, 1);

//   function AddressReaderConfig mkRandCfg(UInt#(32) out_idx, UInt#(32) rankVal, UInt#(32) mult, UInt#(32) base, UInt#(32) in_idx);
//     return AddressReaderConfig{
//       mode: AR_Random,
//       common: AddressReaderCommon{
//         output_idx: fromInteger(0) + truncate(out_idx),
//         rank:       truncate(rankVal),
//         shape_multiplier: mult,
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AR_Rand AR_RandCfg{
//         input_idx:  unpack(truncate(pack(in_idx))) // Int#(32) from UInt
//       }
//     };
//   endfunction

//   function ChannelMessage mkAddrMsg(UInt#(32) a);
//     return unpack(zeroExtend(pack(a)));  // encode address in low bits
//   endfunction

//   function Action drainOne(FIFOF#(ChannelMessage) q, Integer port);
//     return action
//       if (q.notEmpty) begin
//         let m = q.first; q.deq;
//         $display("[OUT %0d] %s", port, fshow(m));
//       end
//     endaction;
//   endfunction

//   // pseudo-random request stream over 0..5 (works with a 2x3 dataset)
//   function UInt#(32) reqGen(UInt#(32) n); return (n * 5 + 1) % 6; endfunction

//   Reg#(UInt#(32)) cycles      <- mkReg(0);
//   Reg#(UInt#(32)) reqs_sent   <- mkReg(0);
//   let req_port = 0;

//   mkAutoFSM(
//     seq
//       // Configure: out=0, rank from file, mult=1, base=0, request input=0
//       action
//         let _ <- reader.allocate(tuple2(tagged Valid mkRandCfg(0, 0, 1, 0, fromInteger(req_port)),
//                                         tagged Invalid));
//       endaction

//       // Issue an address request every 7 cycles
//       while (cycles < 512) seq
//         action
//           if (cycles % 7 == 1 && ins[req_port].notFull) begin
//             let addr = reqGen(reqs_sent);
//             ins[req_port].enq(mkAddrMsg(addr));
//             reqs_sent <= reqs_sent + 1;
//             $display("[IN  %0d] addr %0d (req %0d)", req_port, addr, reqs_sent + 1);
//           end

//           for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p=p+1) drainOne(outs[p], p);
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule

module mkLinearWriterTest(Empty);

    // Fabric
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage))  ins  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage))  outs <- replicateM(mkFIFOF);

    Reg#(SelectedIOUnit) selected <- mkReg(AW_Linear_Selected);
    let dut <- mkAW_Linear(ins, selected);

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
        let _ <- dut.allocate(tuple2(tagged Valid tagged Tag_AW_Linear cfg, tagged Invalid));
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

// // ================== Dynamic Writer Test ==================
// module mkDynamicWriterTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   // Use separate files (ids) from other tests to avoid clobbering
//   let writer <- mkAW_Dynamic(ins, outs, 2, 3);

//   function AddressWriterConfig mkDynWCfg(UInt#(32) data_in_idx
//                                        , UInt#(32) rankVal
//                                        , UInt#(32) mult
//                                        , UInt#(32) base
//                                        , UInt#(32) pulse_in_idx
//                                        , Int#(32)  stride);
//     return AddressWriterConfig{
//       mode: AW_Dynamic,
//       common: AddressWriterCommon{
//         input_idx:  truncate(data_in_idx),
//         output_idx: 0,
//         rank:       truncate(rankVal),
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AW_Dyn AW_DynCfg{
//         shape_multiplier: mult,
//         base_addr:        base,     // writer ignores; uses common.base_addr
//         stride:           stride,
//         input_idx:        unpack(truncate(pack(pulse_in_idx)))
//       }
//     };
//   endfunction

//   function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction
//   function ChannelMessage mkPulse(); return unpack(0); endfunction

//   // sample tiles + stop tokens (same pattern as linear writer test)
//   Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
//   Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

//   Reg#(UInt#(32)) cycles <- mkReg(0);
//   Reg#(UInt#(32)) sent   <- mkReg(0);

//   let data  = 0;  // data tiles port
//   let pulse = 1;  // pulses port

//   mkAutoFSM(
//     seq
//       // Configure: data_in=0, rank=3, mult=1, base=2 (pads two zeros first), pulse_in=1, stride=1
//       action
//         let _ <- writer.allocate(tuple2(tagged Valid mkDynWCfg(fromInteger(data), 3, 1, 2, fromInteger(pulse), 1),
//                                         tagged Invalid));
//       endaction

//       // Drive: every 5 cycles enqueue (pulse + data) if space; send 6 tiles
//       while (cycles < 300) seq
//         action
//           if (cycles % 5 == 1 && sent < 6) begin
//             // pulse
//             ins[pulse].enq(mkPulse());

//             // data (tile + stop token)
//             case (sent)
//               0: ins[data].enq(mkMsg(t0, 0));
//               1: ins[data].enq(mkMsg(t1, 1));
//               2: ins[data].enq(mkMsg(t2, 0));
//               3: ins[data].enq(mkMsg(t3, 1));
//               4: ins[data].enq(mkMsg(t4, 0));
//               5: ins[data].enq(mkMsg(t5, 3)); // closes dims up to rank
//             endcase

//             $display("[DW] enq pulse+tile %0d", sent);
//             sent <= sent + 1;
//           end
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule


// // ================== Random Writer Test ==================
// module mkRandomWriterTest(Empty);

//   Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) ins  <- replicateM(mkFIFOF);
//   Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outs <- replicateM(mkFIFOF);

//   // Separate files (ids)
//   let writer <- mkAW_Random(ins, outs, 4, 5);

//   function AddressWriterConfig mkRandWCfg(UInt#(32) data_in_idx
//                                          , UInt#(32) rankVal
//                                          , UInt#(32) mult
//                                          , UInt#(32) base
//                                          , UInt#(32) addr_in_idx);
//     return AddressWriterConfig{
//       mode: AW_Random,
//       common: AddressWriterCommon{
//         input_idx:  truncate(data_in_idx), // data tiles
//         output_idx: 0,
//         rank:       truncate(rankVal),
//         base_addr:  base
//       },
//       mode_cfg: tagged Tag_AW_Rand AW_RandCfg{
//         shape_multiplier: mult,
//         base_addr:        base, // ignored by writer
//         input_idx:        unpack(truncate(pack(addr_in_idx))) // address port
//       }
//     };
//   endfunction

//   function ChannelMessage mkMsg(Bit#(256) t, StopToken st);
//     return ChannelMessage{ body: tagged Tag_Data tuple2(tagged Tag_Tile t, st) };
//   endfunction
//   function ChannelMessage mkAddr(UInt#(32) a); return unpack(zeroExtend(pack(a))); endfunction

//   // tiles + stop tokens (same as above)
//   Bit#(256) t0 = 256'hccc3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
//   Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
//   Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
//   Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

//   Reg#(UInt#(32)) cycles <- mkReg(0);
//   Reg#(UInt#(32)) sent   <- mkReg(0);

//   let data = 0;  // tiles
//   let addr = 1;  // logical indices

//   mkAutoFSM(
//     seq
//       // Configure: data_in=0, rank=3, mult=1, base=1 (pads one zero), addr_in=1
//       action
//         let _ <- writer.allocate(tuple2(tagged Valid mkRandWCfg(fromInteger(data), 3, 1, 1, fromInteger(addr)),
//                                         tagged Invalid));
//       endaction

//       // Issue (address + matching data) every 6 cycles; addresses 0..5 in order
//       while (cycles < 300) seq
//         action
//           if (cycles % 6 == 1 && sent < 6) begin
//             // address
//             ins[addr].enq(mkAddr(sent));

//             // data aligned with requested logical index (stop tokens define logical boundaries)
//             case (sent)
//               0: ins[data].enq(mkMsg(t0, 0));
//               1: ins[data].enq(mkMsg(t1, 1));
//               2: ins[data].enq(mkMsg(t2, 0));
//               3: ins[data].enq(mkMsg(t3, 1));
//               4: ins[data].enq(mkMsg(t4, 0));
//               5: ins[data].enq(mkMsg(t5, 3));
//             endcase

//             $display("[RW] enq addr=%0d + tile %0d", sent, sent);
//             sent <= sent + 1;
//           end
//           cycles <= cycles + 1;
//         endaction
//       endseq

//       action $finish(0); endaction
//     endseq
//   );
// endmodule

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
  let sg <- mkSelectGen(outs, selected_io_unit);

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
    let _ <- sg.allocate(tuple2(tagged Valid mkSGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))), tagged Invalid));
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
  let mdg <- mkMetaDataGen(outs, selected_io_unit);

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
    let _ <- mdg.allocate(tuple2(tagged Valid mkMDGCfg(0, tshape, unpack(zeroExtend(pack(sel_file)))), tagged Invalid));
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