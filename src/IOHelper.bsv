package IOHelper;
import StmtFSM::*;
import RegFile::*;
import Vector::*;
import Types::*;

// ========================= Interfaces =========================

interface IOEncoder#(type t);
  method Action writeShape(UInt#(32) rank, Vector#(8, UInt#(32)) dims);
  method Action writeTile(t tile);  // exactly 256 bits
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

  // Clear both files once
  rule init_shape (!initS);
    let f <- $fopen("shape.hex", "w");
    if (f == InvalidFile) begin
      $display("ERROR: Could not create %0s", "shape.hex");
      $finish(1);
    end
    $fclose(f);
    initS <= True;
  endrule

  rule init_tiles (!initT);
    let f <- $fopen("tiles.hex", "w");
    if (f == InvalidFile) begin
      $display("ERROR: Could not create %0s", "tiles.hex");
      $finish(1);
    end
    $fclose(f);
    initT <= True;
  endrule

  // shape.hex format: 9 lines of 32-bit hex (no 0x)
  // line 0: rank; lines 1..8: dims[0..7]
  method Action writeShape(UInt#(32) rank, Vector#(8, UInt#(32)) dims)
    if (initS);
    let f <- $fopen("shape.hex", "w");
    if (f == InvalidFile) begin
      $display("ERROR: Could not open %0s for write", "shape.hex");
      $finish(1);
    end
    $fdisplay(f, "%08x", pack(rank));
    for (Integer i = 0; i < 8; i = i + 1)
      $fdisplay(f, "%08x", pack(dims[i]));
    $fclose(f);
  endmethod

  // tiles.hex format: each line is 256-bit in 64 hex chars (no spaces)
  method Action writeTile(t tile) if (initT);
    let f <- $fopen("tiles.hex", "a");
    if (f == InvalidFile) begin
      $display("ERROR: Could not open %0s for append", "tiles.hex");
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

module mkIOReader#(UInt#(32) maxTiles)
  (IOReader);

  // Backing files
  RegFile#(UInt#(32), Bit#(32))   shapeRF <- mkRegFileLoad("shape.hex", 0, 8);
  RegFile#(UInt#(32), Bit#(256))  tilesRF <- mkRegFileLoad("tiles.hex", 0, 1024);

  // Shape preload state
  Reg#(Bool)      shapeLoaded <- mkReg(False);
  Reg#(UInt#(4))  shapeIdx    <- mkReg(0);        // 0..8
  Reg#(UInt#(32)) rkReg       <- mkReg(0);
  Vector#(8, Reg#(UInt#(32))) dimsReg <- replicateM(mkReg(1));

  // Stream tiles
  Reg#(Bool)      opened    <- mkReg(False);
  Reg#(Bool)      shapeDone <- mkReg(False);
  Reg#(UInt#(32)) idx       <- mkReg(0);

  // Preload one word per cycle (single port usage)
  rule preload_shape (!shapeLoaded && (shapeIdx < 9));
    let w = shapeRF.sub(zeroExtend(shapeIdx));
    if (shapeIdx == 0) rkReg <= unpack(w);
    else begin
      let di = shapeIdx - 1;      // 1..8 -> 0..7
      dimsReg[di] <= unpack(w);
    end
    if (shapeIdx == 8) begin
        shapeLoaded <= True;
    end else begin
        shapeIdx <= shapeIdx + 1;
    end
  endrule

  method Action open(String _ignored);
    opened    <= True;
    shapeDone <= False;
    idx       <= 0;
    // shapeLoaded remains whatever it is; if not done, preload rule continues
  endmethod

  method ActionValue#(Maybe#(Tuple2#(UInt#(32), Vector#(8, UInt#(32))))) readShape() if (opened && !shapeDone);
    if (shapeLoaded) begin
      Vector#(8, UInt#(32)) dims;
      for (Integer i=0; i<8; i=i+1) dims[i] = dimsReg[i];
      shapeDone <= True;
      return tagged Valid tuple2(rkReg, dims);
    end
    else return tagged Invalid;   // not ready yet; call again next cycle
  endmethod

  method ActionValue#(Maybe#(Bit#(256))) readTile() if (opened && shapeDone);
    if (idx < 1024) begin
      let t = tilesRF.sub(idx);
      idx <= idx + 1;
      return tagged Valid t;
    end
    else return tagged Invalid;
  endmethod

method ActionValue#(Maybe#(Bit#(256))) readTileAt(UInt#(32) i) if (opened && shapeDone);
    if (i < 1024) begin                  // or fromInteger(MAX_TILES)
        let t = tilesRF.sub(i);
        return tagged Valid t;
    end
    else return tagged Invalid;
endmethod

  method Action close() if (opened);
    opened    <= False;
    shapeDone <= False;
    // keep shapeLoaded + cached regs; fine for re-open or reuse
  endmethod
endmodule

// ========================= Tests ==============================

module mkIOEncoderTest(Empty);
  IOEncoder#(Bit#(256)) enc <- mkIOEncoder();

  Vector#(8, UInt#(32)) dims = replicate(0);
  dims[0] = 2; dims[1] = 3;

  Bit#(256) t0 = 256'h0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t1 = 256'h1111111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t2 = 256'h2222222222222222333333333333333444444444444444555555555555555666;
  Bit#(256) t3 = 256'h7771111111111111222222222222222233333333333333334444444444444444;
  Bit#(256) t4 = 256'h8883456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF;
  Bit#(256) t5 = 256'h9991111111111111222222222222222233333333333333334444444444444444;

  mkAutoFSM(seq
    enc.writeShape(2, dims);
    enc.writeTile(t0);
    enc.writeTile(t1);
    enc.writeTile(t2);
    enc.writeTile(t3);
    enc.writeTile(t4);
    enc.writeTile(t5);
    enc.close();
  endseq);
endmodule

module mkIOReaderTest(Empty);
  // maxTiles = 2 for this test
  IOReader r <- mkIOReader(2);
  Reg#(Bool) breaker <- mkReg(True);

  mkAutoFSM(seq
    r.open("ignored");
    while (breaker) seq
        action
        let mshape <- r.readShape();
        if (mshape matches tagged Valid .sh) begin
            let rk  = tpl_1(sh);
            let dsv = tpl_2(sh);
            $display("READ SHAPE: rank=%0d dims=%0d %0d %0d %0d %0d %0d %0d %0d",
                    rk, dsv[0], dsv[1], dsv[2], dsv[3], dsv[4], dsv[5], dsv[6], dsv[7]);
            breaker <= False;
        end
        endaction
    endseq

    action let mt <- r.readTile();
      if (mt matches tagged Valid .t) $display("TILE0 = %064h", t);
      else                            $display("TILE0 = <invalid>");
    endaction

    action let mt <- r.readTile();
      if (mt matches tagged Valid .t) $display("TILE1 = %064h", t);
      else                            $display("TILE1 = <invalid>");
    endaction

    r.close();
  endseq);
endmodule

endpackage
