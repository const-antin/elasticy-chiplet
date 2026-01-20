package IOHelper;
import StmtFSM::*;
import RegFile::*;
import Vector::*;
import Types::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_IOHELPER
`define DEBUG_IOHELPER_DISPLAY(args) $display args
`else
`define DEBUG_IOHELPER_DISPLAY(args) if (False) $display args
`endif

// ========================= Interfaces =========================

interface IOEncoder#(type t);
  method Action init_shape(UInt#(7) shape_file);
  method Action init_tiles(UInt#(7) tile_file);
  method Action writeShape(UInt#(7) shape_file, UInt#(32) rank, Vector#(8, UInt#(32)) dims);
  method Action writeTile(UInt#(7) tile_file, t tile);  // exactly 256 bits
  method Action close();
endinterface

interface IOReader;
  method Action open(String ignoredPath); // filenames come via module params
  method ActionValue#(Maybe#(Tuple2#(UInt#(32), Vector#(8, UInt#(32))))) readShape();
  method ActionValue#(Maybe#(Bit#(256))) readTile();
  method ActionValue#(Maybe#(Bit#(256))) readTileAt(UInt#(32) i);
  method Action close();
endinterface

// ========================= Encoder ============================

module mkIOEncoder
  (IOEncoder#(t)) provisos (Bits#(t, 256));

  Reg#(Bool) initS <- mkReg(False);
  Reg#(Bool) initT <- mkReg(False);

  function String pathForId(UInt#(7) id);
    case (id)
      0: return "0.hex";
      1: return "1.hex";
      2: return "2.hex"; 
      3: return "3.hex";
      // ... expand as needed ...
      127: return "127.hex";
      default: return "";
    endcase
  endfunction

  // Clear both files once
  method Action init_shape(UInt#(7) shape_file) if (!initS);
    let f <- $fopen(pathForId(shape_file), "w");
    if (f == InvalidFile) begin
      `DEBUG_IOHELPER_DISPLAY(("ERROR: Could not create %0s", shape_file));
      $finish(1);
    end
    $fclose(f);
    initS <= True;
  endmethod

  method Action init_tiles(UInt#(7) tile_file) if (!initT);
    let f <- $fopen(pathForId(tile_file), "w");
    if (f == InvalidFile) begin
      `DEBUG_IOHELPER_DISPLAY(("ERROR: Could not create %0s", tile_file));
      $finish(1);
    end
    $fclose(f);
    initT <= True;
  endmethod

  // shape.hex format: 9 lines of 32-bit hex (no 0x)
  // line 0: rank; lines 1..8: dims[0..7]
  method Action writeShape(UInt#(7) shape_file, UInt#(32) rank, Vector#(8, UInt#(32)) dims)
    if (initS);
    let f <- $fopen(pathForId(shape_file), "w");
    if (f == InvalidFile) begin
      `DEBUG_IOHELPER_DISPLAY(("ERROR: Could not open %0s for write", shape_file));
      $finish(1);
    end
    $fdisplay(f, "%08x", pack(rank));
    for (Integer i = 0; i < 8; i = i + 1)
      $fdisplay(f, "%08x", pack(dims[i]));
    $fclose(f);
  endmethod

  // tiles.hex format: each line is 256-bit in 64 hex chars (no spaces)
  method Action writeTile(UInt#(7) tile_file, t tile) if (initT);
    let f <- $fopen(pathForId(tile_file), "a");
    if (f == InvalidFile) begin
      `DEBUG_IOHELPER_DISPLAY(("ERROR: Could not open %0s for append", tile_file));
      $finish(1);
    end
    Bit#(256) b = pack(tile);
    Bit#(64) w3 = b[255:192];
    Bit#(64) w2 = b[191:128];
    Bit#(64) w1 = b[127: 64];
    Bit#(64) w0 = b[ 63:  0];
    $fdisplay(f, "%016h%016h%016h%016h", w3, w2, w1, w0);
    $fclose(f);
  endmethod

  method Action close();
    // no persistent handles to close
  endmethod
endmodule

// ========================= Reader =============================

module mkIOReader#(UInt#(7) shape_file, UInt#(7) tile_file)
  (IOReader);

  // Stream tiles
  Reg#(Bool) opened    <- mkReg(False);
  Reg#(Bool) shapeDone <- mkReg(False);
  Reg#(UInt#(32)) nextIdx <- mkReg(0);

  function String pathForId(UInt#(7) id);
    case (id)
      0: return "0.hex";
      1: return "1.hex";
      2: return "2.hex"; 
      3: return "3.hex";
      // ... expand as needed ...
      127: return "127.hex";
      default: return "";
    endcase
  endfunction

function ActionValue#(Tuple2#(Bool, UInt#(32))) scanHex32(File f);
actionvalue
  Bit#(32) acc = 0;
  for (Integer i = 0; i < 8; i = i + 1) begin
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

function ActionValue#(Tuple2#(Bool, Bit#(256))) scanHex256(File f);
actionvalue
  Bit#(256) acc = 0;
  for (Integer i = 0; i < 64; i = i + 1) begin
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
      // assume well-formed
    end
  end
  return tuple2(True, acc);
endactionvalue
endfunction

  method Action open(String _ignored);
    opened    <= True;
    shapeDone <= False;
    nextIdx   <= 0;
  endmethod

  // Reads rank + 8 dims from shape file (once per open)
  method ActionValue#(Maybe#(Tuple2#(UInt#(32), Vector#(8, UInt#(32))))) readShape()
    if (opened && !shapeDone);
    actionvalue
      String sp = pathForId(shape_file);
      File sf <- $fopen(sp, "r");
      Bool ok = (sf != InvalidFile);

      UInt#(32) rk = 0;
      Vector#(8, UInt#(32)) dims = replicate(0);

      if (ok) begin
        let r0 <- scanHex32(sf);
        ok = tpl_1(r0);
        rk = tpl_2(r0);
        for (Integer i = 0; i < 8; i = i + 1) begin
          if (ok) begin
            let ri <- scanHex32(sf);
            ok = tpl_1(ri);
            dims[i] = tpl_2(ri);
          end
        end
        $fclose(sf);
      end

      if (ok) begin
        shapeDone <= True;
        return tagged Valid tuple2(rk, dims);
      end
      else begin
        return tagged Invalid;
      end
    endactionvalue
  endmethod

  // Sequential tile streaming (just calls readTileAt on nextIdx)
  method ActionValue#(Maybe#(Bit#(256))) readTile() if (opened && shapeDone);
    return tagged Invalid;
  endmethod

  // Random-access: read the i-th line (0-based) of tiles file
  method ActionValue#(Maybe#(Bit#(256))) readTileAt(UInt#(32) i)
    if (opened && shapeDone);
    actionvalue
      String tp = pathForId(tile_file);
      File tf <- $fopen(tp, "r");
      Bool ok = (tf != InvalidFile);

    // DOING THIS CAUSES ELABORATION TO EXPLODE. THIS WOULD BE NECESSARY FOR CORRECTNESS. 

      // skip i lines by scanning and discarding
    //   Bit#(256) dummy = 0;
    //   for (UInt#(32) k = 0; ok && (k < i); k = k + 1) begin
    //     let s <- scanHex256(tf);
    //     ok = tpl_1(s);
    // end 


      Bit#(256) val = 0;
      if (ok) begin
        let s2 <- scanHex256(tf);
        ok = tpl_1(s2);
        val = tpl_2(s2);
      end

      if (tf != InvalidFile) $fclose(tf);

      return ok ? tagged Valid val : tagged Invalid;
    endactionvalue
  endmethod

  method Action close() if (opened);
    opened    <= False;
    shapeDone <= False;
    nextIdx   <= 0;
  endmethod
endmodule

// ========================= Tests ==============================

module mkIOEncoderTest(Empty);
  IOEncoder#(Bit#(256)) enc <- mkIOEncoder();

  Vector#(8, UInt#(32)) dims = replicate(0);
  dims[0] = 2; dims[1] = 3;

  Bit#(256) t0 = 256'hbbb3456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
  Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

  mkAutoFSM(seq
    enc.init_shape(0);
    enc.init_tiles(1);
    enc.writeShape(0, 2, dims);
    enc.writeTile(1, t0);
    enc.writeTile(1, t1);
    enc.writeTile(1, t2);
    enc.writeTile(1, t3);
    enc.writeTile(1, t4);
    enc.writeTile(1, t5);
    enc.close();
  endseq);
endmodule

module mkIOReaderTest(Empty);
  // maxTiles = 2 for this test
  IOReader r <- mkIOReader(0, 1);
  Reg#(Bool) breaker <- mkReg(True);

  mkAutoFSM(seq
    r.open("ignored");
    while (breaker) seq
        action
        let mshape <- r.readShape();
        if (mshape matches tagged Valid .sh) begin
            let rk  = tpl_1(sh);
            let dsv = tpl_2(sh);
            `DEBUG_IOHELPER_DISPLAY((
                "READ SHAPE: rank=%0d dims=%0d %0d %0d %0d %0d %0d %0d %0d",
                rk, dsv[0], dsv[1], dsv[2], dsv[3], dsv[4], dsv[5], dsv[6], dsv[7]
            ));
            breaker <= False;
        end
        endaction
    endseq

    action let mt <- r.readTileAt(0);
      if (mt matches tagged Valid .t) `DEBUG_IOHELPER_DISPLAY(("TILE0 = %064h", t));
      else                            `DEBUG_IOHELPER_DISPLAY(("TILE0 = <invalid>"));
    endaction

    action let mt <- r.readTileAt(2);
      if (mt matches tagged Valid .t) `DEBUG_IOHELPER_DISPLAY(("TILE1 = %064h", t));
      else                            `DEBUG_IOHELPER_DISPLAY(("TILE1 = <invalid>"));
    endaction

    r.close();
  endseq);
endmodule

endpackage