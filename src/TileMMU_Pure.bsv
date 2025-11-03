package TileMMU_Pure;
import Types::*;
import Vector::*;
import FloatingPoint::*;

// 16-lane vector of BF16 elements
typedef Vector#(TILE_SIZE, Bit#(SCALAR_W)) Vec16;

// Tiny leaf: BF16 add
interface BF16Add_IFC;
  (* always_ready, always_enabled *)
  method Bit#(SCALAR_W) add(Bit#(SCALAR_W) a, Bit#(SCALAR_W) b);
endinterface

(* synthesize *)
module mkBF16Add(BF16Add_IFC);
  method Bit#(SCALAR_W) add(Bit#(SCALAR_W) a, Bit#(SCALAR_W) b);
    FloatingPoint#(8,7) ax = unpack(a);
    FloatingPoint#(8,7) bx = unpack(b);
    return pack(ax + bx);
  endmethod
endmodule

// Tiny leaf: BF16 mul
interface BF16Mul_IFC;
  (* always_ready, always_enabled *)
  method Bit#(SCALAR_W) mul(Bit#(SCALAR_W) a, Bit#(SCALAR_W) b);
endinterface

(* synthesize *)
module mkBF16Mul(BF16Mul_IFC);
  method Bit#(SCALAR_W) mul(Bit#(SCALAR_W) a, Bit#(SCALAR_W) b);
    FloatingPoint#(8,7) ax = unpack(a);
    FloatingPoint#(8,7) bx = unpack(b);
    return pack(ax * bx);
  endmethod
endmodule

// Dot product leaf built from BF16Mul/Add instances (compiled once, reused)
interface Dot16_IFC;
  (* always_ready, always_enabled *)
  method Bit#(SCALAR_W) dot(Vec16 row, Vec16 col);
endinterface

(* synthesize *)
module mkDot16(Dot16_IFC);
  Integer ts = valueOf(TILE_SIZE); // expect 16

  // 16 multipliers
  Vector#(TILE_SIZE, BF16Mul_IFC) muls <- replicateM(mkBF16Mul);
  // Adder tree: 8 + 4 + 2 + 1 = 15 adders
  Vector#(TDiv#(TILE_SIZE, 2), BF16Add_IFC) add1 <- replicateM(mkBF16Add);
  Vector#(TDiv#(TILE_SIZE, 4), BF16Add_IFC) add2 <- replicateM(mkBF16Add);
  Vector#(TDiv#(TILE_SIZE, 8), BF16Add_IFC) add3 <- replicateM(mkBF16Add);
  BF16Add_IFC add4 <- mkBF16Add;

  method Bit#(SCALAR_W) dot(Vec16 row, Vec16 col);
    // products
    Vector#(TILE_SIZE, Bit#(SCALAR_W)) p = replicate(0);
    for (Integer i = 0; i < ts; i = i + 1)
      p[i] = muls[i].mul(row[i], col[i]);

    // level 1: 16 -> 8
    Vector#(TDiv#(TILE_SIZE, 2), Bit#(SCALAR_W)) s1 = replicate(0);
    for (Integer i = 0; i < ts/2; i = i + 1)
      s1[i] = add1[i].add(p[2*i+0], p[2*i+1]);

    // level 2: 8 -> 4
    Vector#(TDiv#(TILE_SIZE, 4), Bit#(SCALAR_W)) s2 = replicate(0);
    for (Integer i = 0; i < ts/4; i = i + 1)
      s2[i] = add2[i].add(s1[2*i+0], s1[2*i+1]);

    // level 3: 4 -> 2
    Vector#(TDiv#(TILE_SIZE, 8), Bit#(SCALAR_W)) s3 = replicate(0);
    for (Integer i = 0; i < ts/8; i = i + 1)
      s3[i] = add3[i].add(s2[2*i+0], s2[2*i+1]);

    // level 4: 2 -> 1
    return add4.add(s3[0], s3[1]);
  endmethod
endmodule

interface TileMMU_IFC;
  (* always_ready, always_enabled *)
  method Tile mmul(Tile a, Tile b); // computes a * b^T
endinterface

(* synthesize *)
module mkTileMMU_Pure(TileMMU_IFC);

  Integer ts = valueOf(TILE_SIZE);
  Integer w  = valueOf(SCALAR_W);

  // 256 leaf instances; mkDot16 compiles once, then reused
  Vector#(TILE_SIZE, Vector#(TILE_SIZE, Dot16_IFC)) dots <- replicateM(replicateM(mkDot16));

  // Helpers: build all rows/cols as Vec16 (no wide-slice LHS)
  function Vec16 mkRowV(Tile t, Integer r);
    Vec16 v = replicate(0);
    for (Integer k = 0; k < ts; k = k + 1) begin
      Integer idx = r*ts + k;
      v[k] = t[((idx+1)*w)-1 : (idx*w)];
    end
    return v;
  endfunction

  function Vec16 mkColV(Tile t, Integer c);  // from b^T
    Vec16 v = replicate(0);
    for (Integer k = 0; k < ts; k = k + 1) begin
      Integer idx = k*ts + c;
      v[k] = t[((idx+1)*w)-1 : (idx*w)];
    end
    return v;
  endfunction

  method Tile mmul(Tile a, Tile b);
    // Precompute rows/cols (pure wiring)
    Vector#(TILE_SIZE, Vec16) rows = replicate(replicate(0));
    Vector#(TILE_SIZE, Vec16) cols = replicate(replicate(0));
    for (Integer i = 0; i < ts; i = i + 1) rows[i] = mkRowV(a, i);
    for (Integer j = 0; j < ts; j = j + 1) cols[j] = mkColV(b, j);

    // Call leaf dots
    Tile out = 0;
    for (Integer i = 0; i < ts; i = i + 1) begin
      for (Integer j = 0; j < ts; j = j + 1) begin
        Bit#(SCALAR_W) cij = dots[i][j].dot(rows[i], cols[j]);
        Integer oi = i*ts + j;
        out[((oi+1)*w)-1 : (oi*w)] = cij;
      end
    end
    return out;
  endmethod
endmodule

endpackage