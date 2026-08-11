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
      8: return "8.hex";
      9: return "9.hex";
      10: return "10.hex";
      11: return "11.hex";
      12: return "12.hex";
      13: return "13.hex";
      14: return "14.hex";
      15: return "15.hex";
      16: return "16.hex";
      17: return "17.hex";
      18: return "18.hex";
      19: return "19.hex";
      20: return "20.hex";
      21: return "21.hex";
      22: return "22.hex";
      23: return "23.hex";
      24: return "24.hex";
      25: return "25.hex";
      26: return "26.hex";
      27: return "27.hex";
      28: return "28.hex";
      29: return "29.hex";
      30: return "30.hex";
      31: return "31.hex";
      32: return "32.hex";
      33: return "33.hex";
      34: return "34.hex";
      35: return "35.hex";
      36: return "36.hex";
      37: return "37.hex";
      38: return "38.hex";
      39: return "39.hex";
      40: return "40.hex";
      41: return "41.hex";
      42: return "42.hex";
      43: return "43.hex";
      44: return "44.hex";
      45: return "45.hex";
      46: return "46.hex";
      47: return "47.hex";
      48: return "48.hex";
      49: return "49.hex";
      50: return "50.hex";
      51: return "51.hex";
      52: return "52.hex";
      53: return "53.hex";
      54: return "54.hex";
      55: return "55.hex";
      56: return "56.hex";
      57: return "57.hex";
      58: return "58.hex";
      59: return "59.hex";
      60: return "60.hex";
      61: return "61.hex";
      62: return "62.hex";
      63: return "63.hex";
      64: return "64.hex";
      65: return "65.hex";
      66: return "66.hex";
      67: return "67.hex";
      68: return "68.hex";
      69: return "69.hex";
      70: return "70.hex";
      71: return "71.hex";
      72: return "72.hex";
      73: return "73.hex";
      74: return "74.hex";
      75: return "75.hex";
      76: return "76.hex";
      77: return "77.hex";
      78: return "78.hex";
      79: return "79.hex";
      80: return "80.hex";
      81: return "81.hex";
      82: return "82.hex";
      83: return "83.hex";
      84: return "84.hex";
      85: return "85.hex";
      86: return "86.hex";
      87: return "87.hex";
      88: return "88.hex";
      89: return "89.hex";
      90: return "90.hex";
      91: return "91.hex";
      92: return "92.hex";
      93: return "93.hex";
      94: return "94.hex";
      95: return "95.hex";
      96: return "96.hex";
      97: return "97.hex";
      98: return "98.hex";
      99: return "99.hex";
      100: return "100.hex";
      101: return "101.hex";
      102: return "102.hex";
      103: return "103.hex";
      104: return "104.hex";
      105: return "105.hex";
      106: return "106.hex";
      107: return "107.hex";
      108: return "108.hex";
      109: return "109.hex";
      110: return "110.hex";
      111: return "111.hex";
      112: return "112.hex";
      113: return "113.hex";
      114: return "114.hex";
      115: return "115.hex";
      116: return "116.hex";
      117: return "117.hex";
      118: return "118.hex";
      119: return "119.hex";
      120: return "120.hex";
      121: return "121.hex";
      122: return "122.hex";
      123: return "123.hex";
      124: return "124.hex";
      125: return "125.hex";
      126: return "126.hex";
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
