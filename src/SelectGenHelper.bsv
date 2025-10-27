package SelectGenHelper;
import StmtFSM::*;
import RegFile::*;
import Vector::*;
import Types::*;

// ========================= Interfaces =========================

interface SelectGenEncoder#(type t);
  method Action init(UInt#(7) file);
  method Action write(UInt#(7) file, UInt#(128) select);
  method Action close();
endinterface

interface SelectGenReader;
  method Action open(String ignoredPath); // filenames come via module params
  method ActionValue#(Maybe#(UInt#(128))) read();
  method Action close();
endinterface

// ========================= Encoder ============================

module mkSelectGenEncoder (SelectGenEncoder#(t)) provisos (Bits#(t, 256));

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
      $display("ERROR: Could not create %0s", file);
      $finish(1);
    end
    $fclose(f);
    inited <= True;
  endmethod

  // One line that contains all of the select bits
  method Action write(UInt#(7) file, UInt#(128) select) if (inited);
    let f <- $fopen(pathForId(file), "w");
    if (f == InvalidFile) begin
      $display("ERROR: Could not open %0s for write", file);
      $finish(1);
    end
    $fdisplay(f, "%032h", select);
    $fclose(f);
  endmethod

  method Action close();
    // no persistent handles to close
  endmethod
endmodule

// ========================= Reader =============================

module mkSelectGenReader#(UInt#(7) file) (SelectGenReader);

  // Stream tiles
  Reg#(Bool) opened    <- mkReg(False);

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

function ActionValue#(Tuple2#(Bool, UInt#(128))) scanHex128(File f);
actionvalue
  Bit#(128) acc = 0;
  for (Integer i = 0; i < 32; i = i + 1) begin
    Int#(32) ci <- $fgetc(f);
    Bit#(8)  c  = truncate(pack(ci));
    Bit#(4)   h  =
      (c >= 8'h30 && c <= 8'h39) ? truncate(c - 8'h30) :
      (c >= 8'h41 && c <= 8'h46) ? truncate(c - 8'h41 + 8'd10) :
                                   truncate(c - 8'h61 + 8'd10);
    acc = (acc << 4) | zeroExtend(h);
  end
  // consume CR/LF
  Int#(32) cr <- $fgetc(f);
  if (cr != -1) begin
    UInt#(8) ccr = unpack(truncate(pack(cr)));
    if (ccr == 8'h0d) begin
      Int#(32) lf <- $fgetc(f); // optional LF after CR
    end else if (ccr != 8'h0a) begin
      // assume well-formed; nothing to do if not newline
    end
  end
  return tuple2(True, unpack(acc));
endactionvalue
endfunction

  method Action open(String _ignored);
    opened    <= True;
  endmethod

  // Reads rank + 8 dims from shape file (once per open)
  method ActionValue#(Maybe#(UInt#(128))) read() if (opened);
    actionvalue
      String sp = pathForId(file);
      File sf <- $fopen(sp, "r");
      Bool ok = (sf != InvalidFile);

      UInt#(128) selector = 0;

      if (ok) begin
        let r0 <- scanHex128(sf);
        ok = tpl_1(r0);
        selector = tpl_2(r0);
        $fclose(sf);
      end

      if (ok) begin
        return tagged Valid selector;
      end
      else begin
        return tagged Invalid;
      end
    endactionvalue
  endmethod
endmodule

// ========================= Tests ==============================

module mkSelectGenEncoderTest(Empty);
  SelectGenEncoder#(Bit#(256)) enc <- mkSelectGenEncoder();

  UInt#(128) selector = 128'hbbb3456789ABCDEF0123456789abcdef;

  mkAutoFSM(seq
    enc.init(2);
    enc.write(2, selector);
    enc.close();
  endseq);
endmodule

module mkSelectGenReaderTest(Empty);
  // maxTiles = 2 for this test
  SelectGenReader r <- mkSelectGenReader(2);
  Reg#(Bool) breaker <- mkReg(True);

  mkAutoFSM(seq
    r.open("ignored");
    while (breaker) seq
        action
        let data <- r.read();
        if (data matches tagged Valid .d) begin
            $display("READ SELECT: select=%0h", d);
            breaker <= False;
        end
        endaction
    endseq

    r.close();
  endseq);
endmodule

endpackage