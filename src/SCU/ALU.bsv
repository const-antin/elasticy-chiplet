package ALU;

import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import FloatingPoint::*;
import CommitIfc::*;

typedef Tile ChannelMessageBodyBits;

// ---------- Original single-port ALU (kept for backward compat) ----------

interface BinOp;
    method Tile compute(Tile a, Tile b);
endinterface

(* synthesize *)
module mkAddOp(BinOp);
    method Tile compute(Tile a, Tile b);
        return add_tile(a, b);
    endmethod
endmodule

(* synthesize *)
module mkSubOp(BinOp);
    method Tile compute(Tile a, Tile b);
        return sub_tile(a, b);
    endmethod
endmodule

(* synthesize *)
module mkMulOp(BinOp);
    method Tile compute(Tile a, Tile b);
        return mul_tile(a, b);
    endmethod
endmodule

(* synthesize *)
module mkDivOp(BinOp);
    method Tile compute(Tile a, Tile b);
        return div_tile(a, b);
    endmethod
endmodule

interface UnOp;
    method Tile compute(Tile a);
endinterface

(* synthesize *)
module mkNegateOp(UnOp);
    method Tile compute(Tile a);
        return negate_tile(a);
    endmethod
endmodule


interface ALU;
    method Tile compute_unary(Tile x, Opcode opc);
    method Tile compute_binary(Tile x, Tile y, Opcode opc);
endinterface

(* synthesize *)
module mkALU(ALU);
    BinOp add_op <- mkAddOp();
    BinOp sub_op <- mkSubOp();
    BinOp mul_op <- mkMulOp();
    BinOp div_op <- mkDivOp();
    UnOp negate_op <- mkNegateOp();

    method Tile compute_unary(Tile x, Opcode opc);
        case (opc)
            NEGATE_BF16: return negate_op.compute(x);
            default:     return x;
        endcase
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        case (opc)
            ADD_BF16:      return add_op.compute(x, y);
            SUB_BF16:      return sub_op.compute(x, y);
            MUL_BF16:      return mul_op.compute(x, y);
            DIV_BF16:      return div_op.compute(x, y);
            default:       return add_op.compute(x, y);
        endcase
    endmethod
endmodule

// ---------- Shared scalar-only ALU (elementwise + unary, no matmul) ----------
// RWire mux for Accum/AccumBigTile (legacy interface).
// mkUnsafeRWire uses SB scheduling (wset SB wget), allowing write-then-read
// within the same rule.

interface ALU_BinaryPort;
    method ActionValue#(ChannelMessageBodyBits) compute(ChannelMessageBodyBits x, ChannelMessageBodyBits y, Opcode opc);
endinterface

interface ALU_UnaryPort;
    method ActionValue#(ChannelMessageBodyBits) compute(ChannelMessageBodyBits x, Opcode opc);
endinterface

interface SharedALU#(numeric type n_binary, numeric type n_unary);
    interface Vector#(n_binary, ALU_BinaryPort) binary;
    interface Vector#(n_unary, ALU_UnaryPort) unary;
endinterface

module mkSharedScalarALU(SharedALU#(n_binary, n_unary));
    Vector#(n_binary, RWire#(Tuple3#(Tile, Tile, Opcode))) bin_reqs <- replicateM(mkUnsafeRWire);
    Vector#(n_unary, RWire#(Tuple2#(Tile, Opcode))) un_reqs <- replicateM(mkUnsafeRWire);

    BinOp add_op <- mkAddOp();
    BinOp sub_op <- mkSubOp();
    BinOp mul_op <- mkMulOp();
    BinOp div_op <- mkDivOp();
    UnOp negate_op <- mkNegateOp();

    function Tile scalar_binary_result();
        Tile x = ?;
        Tile y = ?;
        Opcode o = ADD_BF16;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(n_binary)); i = i + 1)
            if (bin_reqs[i].wget matches tagged Valid .t) begin
                x = tpl_1(t); y = tpl_2(t); o = tpl_3(t);
            end
        case (o)
            ADD_BF16: return add_op.compute(x, y);
            SUB_BF16: return sub_op.compute(x, y);
            MUL_BF16: return mul_op.compute(x, y);
            DIV_BF16: return div_op.compute(x, y);
            default:  return add_op.compute(x, y);
        endcase
    endfunction

    function Tile unary_result();
        Tile x = ?;
        Opcode o = ID;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(n_unary)); i = i + 1)
            if (un_reqs[i].wget matches tagged Valid .t) begin
                x = tpl_1(t); o = tpl_2(t);
            end
        case (o)
            NEGATE_BF16: return negate_op.compute(x);
            default:     return x;
        endcase
    endfunction

    function ALU_BinaryPort gen_bin(Integer i);
        return (interface ALU_BinaryPort;
            method ActionValue#(Tile) compute(Tile x, Tile y, Opcode opc);
                bin_reqs[i].wset(tuple3(x, y, opc));
                return scalar_binary_result();
            endmethod
        endinterface);
    endfunction

    function ALU_UnaryPort gen_un(Integer i);
        return (interface ALU_UnaryPort;
            method ActionValue#(Tile) compute(Tile x, Opcode opc);
                un_reqs[i].wset(tuple2(x, opc));
                return unary_result();
            endmethod
        endinterface);
    endfunction

    interface binary = genWith(gen_bin);
    interface unary = genWith(gen_un);
endmodule

// BSC cannot (* synthesize *) polymorphic modules; wrap each concrete shape you need.
(* synthesize *)
module mkSharedScalarALU_3_1(SharedALU#(3, 1));
    SharedALU#(3, 1) _inner <- mkSharedScalarALU();
    return _inner;
endmodule


// ---------- Shared matmul ALU (scalar binary lane + spatial GEMM pipeline) --
// All ports use CommitIfc (RecvCommit / SendCommit).
// Binary lane: scalar ops only (add/sub/mul/div). No matmul — that goes
//              through the GEMM pipeline.
// GEMM lane:   n-stage spatial pipeline computing C = A * B^T + X.
//              n^2 MACs per stage, n^3 MACs/cycle in steady state.

typedef Tuple3#(ChannelMessageBodyBits, ChannelMessageBodyBits, Opcode) BinaryALURequest;
typedef Tuple2#(ChannelMessageBodyBits, Opcode) UnaryALURequest;

interface BinaryCommitPort;
    interface RecvCommit#(BinaryALURequest) recv;
    interface SendCommit#(ChannelMessageBodyBits) send;
endinterface

interface UnaryCommitPort;
    interface RecvCommit#(UnaryALURequest) recv;
    interface SendCommit#(ChannelMessageBodyBits) send;
endinterface

interface GemmPort;
    interface RecvCommit#(ChannelMessageBodyBits) recv_a;
    interface RecvCommit#(ChannelMessageBodyBits) recv_b;
    interface RecvCommit#(ChannelMessageBodyBits) recv_x;
    interface SendCommit#(ChannelMessageBodyBits) send;
endinterface

interface SharedMatmulALU;
    interface BinaryCommitPort binary;
    interface GemmPort gemm;
endinterface

// ---- GEMM stage: C += (column k of A) * (column k of B)^T (outer product) ----

function FloatingPoint#(8, 7) flat_tile_elem(
        Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) flat,
        Integer i,
        Integer j);
    Integer tsz = valueOf(TILE_SIZE);
    return flat[fromInteger(i * tsz + j)];
endfunction

function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) flat_tile_row(
        Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) flat,
        Integer i);
    function FloatingPoint#(8, 7) elem(Integer j);
        return flat_tile_elem(flat, i, j);
    endfunction
    return genWith(elem);
endfunction

function Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) flat_tile_to_mat(
        Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) flat);
    function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) row(Integer i);
        return flat_tile_row(flat, i);
    endfunction
    return genWith(row);
endfunction

function FloatingPoint#(8, 7) mat_flat_elem(
        Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) mat,
        Integer flat_i);
    Integer tsz = valueOf(TILE_SIZE);
    return mat[fromInteger(flat_i / tsz)][fromInteger(flat_i % tsz)];
endfunction

function Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) mat_to_flat_tile(
        Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) mat);
    function FloatingPoint#(8, 7) elem(Integer flat_i);
        return mat_flat_elem(mat, flat_i);
    endfunction
    return genWith(elem);
endfunction

function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) outer_update_row(
        Vector#(TILE_SIZE, FloatingPoint#(8, 7)) row_c,
        FloatingPoint#(8, 7) ui,
        Vector#(TILE_SIZE, FloatingPoint#(8, 7)) v);
    function FloatingPoint#(8, 7) upd(Integer j);
        return row_c[fromInteger(j)] + (ui * v[fromInteger(j)]);
    endfunction
    return genWith(upd);
endfunction

function Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) add_outer_rank1(
        Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) c_mat,
        Vector#(TILE_SIZE, FloatingPoint#(8, 7)) u,
        Vector#(TILE_SIZE, FloatingPoint#(8, 7)) v);
    function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) row_out(Integer i);
        return outer_update_row(c_mat[fromInteger(i)], u[fromInteger(i)], v);
    endfunction
    return genWith(row_out);
endfunction

function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) tile_col_k_a(
        Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) a_v,
        UInt#(32) ts,
        UInt#(32) k);
    function FloatingPoint#(8, 7) elem(Integer i);
        return a_v[fromInteger(i) * ts + k];
    endfunction
    return genWith(elem);
endfunction

function Vector#(TILE_SIZE, FloatingPoint#(8, 7)) tile_col_k_b(
        Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) b_v,
        UInt#(32) ts,
        UInt#(32) k);
    function FloatingPoint#(8, 7) elem(Integer j);
        return b_v[fromInteger(j) * ts + k];
    endfunction
    return genWith(elem);
endfunction

// One pipeline stage: accumulate the rank-1 update from A(:,k) and B(:,k).
// noinline: keep this out of the rule's single unfold (reduces G0024 / compile time).
(* noinline *)
function Tile outer_product_step(Tile a, Tile b, Tile c, UInt#(32) k);
    Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) a_v = unpack(a);
    Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) b_v = unpack(b);
    Vector#(TMul#(TILE_SIZE, TILE_SIZE), FloatingPoint#(8, 7)) c_v = unpack(c);
    UInt#(32) ts = fromInteger(valueOf(TILE_SIZE));

    Vector#(TILE_SIZE, FloatingPoint#(8, 7)) u = tile_col_k_a(a_v, ts, k);
    Vector#(TILE_SIZE, FloatingPoint#(8, 7)) v = tile_col_k_b(b_v, ts, k);

    Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) c_mat = flat_tile_to_mat(c_v);
    Vector#(TILE_SIZE, Vector#(TILE_SIZE, FloatingPoint#(8, 7))) c_new = add_outer_rank1(c_mat, u, v);
    return pack(mat_to_flat_tile(c_new));
endfunction

// Shift one stage: pipe[k] <- f(pipe[k-1], k).
(* noinline *)
function Maybe#(Tuple3#(Tile, Tile, Tile)) gemm_shift_stage(
        Maybe#(Tuple3#(Tile, Tile, Tile)) prev_below,
        UInt#(32) k);
    if (prev_below matches tagged Valid .t)
        return tagged Valid tuple3(
            outer_product_step(tpl_2(t), tpl_3(t), tpl_1(t), k),
            tpl_2(t), tpl_3(t));
    else
        return tagged Invalid;
endfunction

(* synthesize *)
module mkSharedMatmulALU(SharedMatmulALU);

    // ---- Binary lane (scalar ops only, no matmul) ----
    FIFOF#(BinaryALURequest) bin_req <- mkFIFOF;
    FIFOF#(Tile) bin_res <- mkFIFOF;

    BinOp add_op <- mkAddOp();
    BinOp sub_op <- mkSubOp();
    BinOp mul_op <- mkMulOp();
    BinOp div_op <- mkDivOp();

    rule binary_compute;
        let {x, y, opc} = bin_req.first;
        bin_req.deq;
        Tile r = case (opc)
            ADD_BF16: add_op.compute(x, y);
            SUB_BF16: sub_op.compute(x, y);
            MUL_BF16: mul_op.compute(x, y);
            DIV_BF16: div_op.compute(x, y);
            default:  add_op.compute(x, y);
        endcase;
        bin_res.enq(r);
    endrule

    RecvCommit#(BinaryALURequest) bin_recv_ifc <- mkRecvCommit(bin_req);
    SendCommit#(Tile) bin_send_ifc <- mkSendCommit(bin_res);

    // ---- Spatial GEMM pipeline ----
    UInt#(32) ts = fromInteger(valueOf(TILE_SIZE));

    FIFOF#(Tile) a_fifo <- mkFIFOF;
    FIFOF#(Tile) b_fifo <- mkFIFOF;
    FIFOF#(Tile) x_fifo <- mkFIFOF;
    FIFOF#(Tile) c_fifo <- mkFIFOF;

    Vector#(TILE_SIZE, Reg#(Maybe#(Tuple3#(Tile, Tile, Tile)))) pipe
        <- replicateM(mkReg(tagged Invalid));

    Bool can_advance = !isValid(pipe[ts - 1]) || c_fifo.notFull;

    rule advance (can_advance);
        if (pipe[ts - 1] matches tagged Valid .t)
            c_fifo.enq(tpl_1(t));

        Maybe#(Tuple3#(Tile, Tile, Tile)) pipe0_new;
        if (a_fifo.notEmpty && b_fifo.notEmpty && x_fifo.notEmpty) begin
            let a = a_fifo.first;
            let b = b_fifo.first;
            let x = x_fifo.first;
            a_fifo.deq;
            b_fifo.deq;
            x_fifo.deq;
            pipe0_new = tagged Valid tuple3(outer_product_step(a, b, x, 0), a, b);
        end else
            pipe0_new = tagged Invalid;

        // Explicit stages (no genWith): avoids extra Prelude list/map unfolding in the rule.
        let prev = readVReg(pipe);
        pipe[0] <= pipe0_new;
        for (UInt#(32) stage = 1; stage < ts; stage = stage + 1)
            pipe[stage] <= gemm_shift_stage(prev[stage - 1], stage);
    endrule

    RecvCommit#(Tile) recv_a_ifc <- mkRecvCommit(a_fifo);
    RecvCommit#(Tile) recv_b_ifc <- mkRecvCommit(b_fifo);
    RecvCommit#(Tile) recv_x_ifc <- mkRecvCommit(x_fifo);
    SendCommit#(Tile) send_c_ifc <- mkSendCommit(c_fifo);

    // ---- Interfaces ----
    interface BinaryCommitPort binary;
        interface recv = bin_recv_ifc;
        interface send = bin_send_ifc;
    endinterface

    interface GemmPort gemm;
        interface recv_a = recv_a_ifc;
        interface recv_b = recv_b_ifc;
        interface recv_x = recv_x_ifc;
        interface send   = send_c_ifc;
    endinterface
endmodule

// Backward-compat alias
typedef SharedMatmulALU SharedGemmALU;

// ---------- Helpers to lift pure functions into ActionValue ----------

function ActionValue#(Tile) liftBinary(
    function Tile f(Tile x, Tile y, Opcode opc),
    Tile x, Tile y, Opcode opc
) = actionvalue return f(x, y, opc); endactionvalue;

function ActionValue#(Tile) liftUnary(
    function Tile f(Tile x, Opcode opc),
    Tile x, Opcode opc
) = actionvalue return f(x, opc); endactionvalue;

endpackage