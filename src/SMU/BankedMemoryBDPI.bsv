// src/SMU/BankedMemoryBDPI.bsv
package BankedMemoryBDPI;

import Types::*;
import PMUTypes::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;          // mkBypassFIFOF, mkPipelineFIFOF
import BankedMemoryIfc::*;       // EntryBits, BankedMemory_IFC

// Flat address: [set | frame]
typedef Bit#(TAdd#(TLog#(SETS), TLog#(FRAMES_PER_SET))) BankAddr;
function BankAddr flatAddr(SET_INDEX set, FRAME_INDEX frame);
  BankAddr s = zeroExtend(pack(set));
  BankAddr f = zeroExtend(pack(frame));
  return (s << valueOf(TLog#(FRAMES_PER_SET))) | f;
endfunction

// BDPI functions (C side uses result-pointer-first for c_mem_read)
import "BDPI" function Bit#(32)  c_mem_new  (Bit#(32) n_entries, Bit#(32) entry_bits);
import "BDPI" function Action    c_mem_write(Bit#(32) hid, Bit#(32) addr, EntryBits data);
import "BDPI" function EntryBits c_mem_read (Bit#(32) hid, Bit#(32) addr);

module mkBankedMemoryBDPI(BankedMemory_IFC);

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------
  Reg#(Bool)     inited      <- mkReg(False);
  Reg#(Bit#(32)) hid         <- mkReg(0);

  // Read pipeline: accept -> (delay 1) -> BDPI read -> response
  // Bypass on rdq/rsp_q to avoid bubbles when producer/consumer fire same cycle.
  FIFOF#(Bit#(32))   rdq      <- mkBypassFIFOF;     // incoming flat addrs
  FIFOF#(Bit#(32))   delay_q  <- mkPipelineFIFOF;   // one-cycle latency bucket
  FIFOF#(EntryBits)  rsp_q    <- mkBypassFIFOF;     // completed data

  // Ensure stage1 runs before stage0, so a free in delay_q lets stage0 pull,
  // and readRsp can see rsp_q enq in the same cycle.
  (* descending_urgency = "rd_stage1_complete, rd_stage0_issue" *)

  // ---------------------------------------------------------------------------
  // Init
  // ---------------------------------------------------------------------------
  rule do_init (!inited);
    Bit#(32) entries    = fromInteger(valueOf(MAX_ENTRIES));
    Bit#(32) entry_bits = fromInteger(valueOf(ENTRY_W)); // numeric width
    hid    <= c_mem_new(entries, entry_bits);
    inited <= True;
  endrule

    // Stage 0: move addr into the one-cycle bucket
  rule rd_stage0_issue (inited && rdq.notEmpty && delay_q.notFull);
    let a = rdq.first; rdq.deq;
    delay_q.enq(a);
  endrule

  // Stage 1: next cycle, perform BDPI read and enqueue response
  rule rd_stage1_complete (inited && delay_q.notEmpty && rsp_q.notFull);
    let a = delay_q.first; delay_q.deq;
    EntryBits bits = c_mem_read(hid, a);
    rsp_q.enq(bits);
  endrule

  // ---------------------------------------------------------------------------
  // Writes
  // ---------------------------------------------------------------------------
  method Action write(SET_INDEX set, FRAME_INDEX frame, PMUTaggedTile tile) if (inited);
    EntryBits eb = pack(tuple2(tile.st, tile.t));
    c_mem_write(hid, zeroExtend(flatAddr(set, frame)), eb);
  endmethod

  // ---------------------------------------------------------------------------
  // Reads: 1-cycle latency, 1/cycle throughput (no bubbles)
  // ---------------------------------------------------------------------------

  // Accept 1 request per cycle (or more if caller can present them), no bubble
  method Action readReq(SET_INDEX set, FRAME_INDEX frame) if (inited && rdq.notFull);
    rdq.enq(zeroExtend(flatAddr(set, frame)));
  endmethod

  // Consume response (can be same cycle as stage1 completes, bypass FIFO)
  method ActionValue#(PMUTaggedTile) readRsp if (rsp_q.notEmpty);
    let e = rsp_q.first; rsp_q.deq;
    Tuple2#(StopToken, Tile) tup = unpack(e);
    return PMUTaggedTile { t: tpl_2(tup), st: tpl_1(tup) };
  endmethod

endmodule

endpackage

