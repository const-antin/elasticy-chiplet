package SelectGenHelper;
import StmtFSM::*;
import RegFile::*;
import Vector::*;
import Types::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_SELECTGENHELPER
`define DEBUG_SELECTGENHELPER_DISPLAY(args) $display args
`else
`define DEBUG_SELECTGENHELPER_DISPLAY(args) if (False) $display args
`endif

// ========================= Interfaces =========================

interface SelectGenEncoder#(type t);
  method Action init(UInt#(7) file);
  method Action write(UInt#(7) file, UInt#(128) select);
endinterface

// ---- Interface ----
interface SelectGenReader;
  method Action open(String file);                   // begin load (one-time)
  method ActionValue#(UInt#(128)) read(Int#(32) i);  // read table[i] after open completes
  method Action close();                             // invalidate table
  method Bool ready();                               // true once fully loaded
  method Bool active();                              // true while loading
endinterface

// ========================= Encoder ============================

module mkSelectGenEncoder (SelectGenEncoder#(t)) provisos (Bits#(t, 128));

  Reg#(Bool) inited <- mkReg(False);

  function String pathForId(UInt#(7) id);
    case (id)
      0: return "0.hex";
      1: return "1.hex";
      2: return "2.hex"; 
      3: return "3.hex";
      4: return "4.hex";
      5: return "5.hex";
      6: return "6.hex";
      7: return "7.hex";
      // ... expand as needed ...
      127: return "127.hex";
      default: return "";
    endcase
  endfunction

  // Clear both files once
  method Action init(UInt#(7) file) if (!inited);
    let f <- $fopen(pathForId(file), "w");
    if (f == InvalidFile) begin
      `DEBUG_SELECTGENHELPER_DISPLAY(("ERROR: Could not create %0s", file));
      $finish(1);
    end
    $fclose(f);
    inited <= True;
  endmethod

  // One line that contains all of the select bits
  method Action write(UInt#(7) file, UInt#(128) select) if (inited);
    let f <- $fopen(pathForId(file), "w");
    if (f == InvalidFile) begin
      `DEBUG_SELECTGENHELPER_DISPLAY(("ERROR: Could not open %0s for write", file));
      $finish(1);
    end
    $fdisplay(f, "%032h", select);
    $fclose(f);
  endmethod

endmodule

// ========================= Reader =============================

module mkSelectGenReader (SelectGenReader);

// Storage: whole table in a single reg (random-read, single-cycle)
  Reg#(Vector#(64, UInt#(128))) tables <- mkReg(replicate(0));

  // Loader state
  Reg#(Bool)        isOpen  <- mkReg(False);
  Reg#(Bool)        loading <- mkConfigReg(False);
  Reg#(UInt#(7))    li      <- mkReg(0);
  Reg#(File)        f       <- mkRegU();

  // 32 hex chars -> 128 bits (tolerates CR/LF)
    function ActionValue#(Tuple2#(Bool, UInt#(128))) scanHex128(File fh);
        actionvalue
        Bit#(128) acc = 0;
        // try to read first char; if EOF, signal no more data
        Int#(32) c0 <- $fgetc(fh);
        let rv = tuple2(False, 0);
        if (c0 != -1) begin
            Bit#(8) c = truncate(pack(c0));
            Bit#(4) h =
                (c >= 8'h30 && c <= 8'h39) ? truncate(c - 8'h30) :
                (c >= 8'h41 && c <= 8'h46) ? truncate(c - 8'h41 + 8'd10) :
                (c >= 8'h61 && c <= 8'h66) ? truncate(c - 8'h61 + 8'd10) : 4'h0;
            acc = (acc << 4) | zeroExtend(h);
            // read remaining 31 hex nybbles
            for (Integer k = 1; k < 32; k = k + 1) begin
                Int#(32) ci <- $fgetc(fh);
                if (ci != -1) begin // short line -> stop
                    Bit#(8) cc = truncate(pack(ci));
                    Bit#(4) hh =
                    (cc >= 8'h30 && cc <= 8'h39) ? truncate(cc - 8'h30) :
                    (cc >= 8'h41 && cc <= 8'h46) ? truncate(cc - 8'h41 + 8'd10) :
                    (cc >= 8'h61 && cc <= 8'h66) ? truncate(cc - 8'h61 + 8'd10) : 4'h0;
                    acc = (acc << 4) | zeroExtend(hh);
                end
            end
            // consume optional CR/LF
            Int#(32) cr <- $fgetc(fh);
            if (cr == 13) begin Int#(32) _lf <- $fgetc(fh); end
            rv = tuple2(True, unpack(acc));
        end
        return rv;
        endactionvalue
    endfunction

    Reg#(UInt#(7)) loadedLines <- mkReg(0);

  // Stream file lines into table (64 cycles)
    rule do_load (loading);
        let r <- scanHex128(f);
        if (!tpl_1(r)) begin
            $fclose(f);
            loading     <= False;
            isOpen      <= True;
        end
        else begin
            Vector#(64, UInt#(128)) t = tables;
            t[li]      = tpl_2(r);
            tables     <= t;
            loadedLines <= li + 1;
            if (li == 63) begin
            $fclose(f);
            loading <= False;
            isOpen  <= True;
            end else begin
            li <= li + 1;
            end
        end
    endrule

  // ---- Methods ----
  method Action open(String path) if (!loading && !isOpen);
    File fh <- $fopen(path, "r");
    if (fh == InvalidFile) $fatal(1, "SelectGenHelper64: cannot open %0s", path);
    f       <= fh;
    li      <= 0;
    loading <= True;
  endmethod

  method ActionValue#(UInt#(128)) read(Int#(32) i) if (isOpen && !loading);
    let x = tables[i];
    return x;
  endmethod

  method Action close();
    // If currently loading, abort and close the file handle
    if (loading) begin
      $fclose(f);
    end
    // Reset all state to allow clean re-opening
    isOpen  <= False;
    loading <= False;
    li      <= 0;
  endmethod

  method Bool ready();
    return (isOpen && !loading);
  endmethod

  method Bool active();
    return loading;
  endmethod 
endmodule

// ========================= Tests ==============================

module mkSelectGenEncoderTest(Empty);
  SelectGenEncoder#(Bit#(128)) enc <- mkSelectGenEncoder();

  UInt#(128) selector = 128'hbbb3456789ABCDEF0123456789abcdef;

  mkAutoFSM(seq
    enc.init(2);
    enc.write(2, selector);
  endseq);
endmodule

// module mkSelectGenReaderTest(Empty);
//   // maxTiles = 2 for this test
//   SelectGenReader r <- mkSelectGenReader();
//   Reg#(Bool) breaker <- mkReg(True);

//   mkAutoFSM(seq
//     // r.open("ignored");
//     while (breaker) seq
//         action
//         let data <- r.read(2);
//         if (data matches tagged Valid .d) begin
//             $display("READ SELECT: select=%0h", d);
//             breaker <= False;
//         end
//         endaction
//     endseq

//   endseq);
// endmodule

endpackage