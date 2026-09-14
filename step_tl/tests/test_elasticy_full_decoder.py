from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import *
from step_py.functions import map_fn, init_fn, map_accum_fn, accum_fn
from networkx import MultiDiGraph
from rewrite.broadcast import infer_broadcast
from step_py.utility_ops import ConsumerContext, PrinterContext
from tests.expert_tiling_sweep import TilingSchedule, create_gate_up_down_ops
from utils.draw_graph import save_graph_format
from sim import SimConfig, serialize, simulate, HBMConfig
from utils.gold_checking import check_gold_tensor
from torch import nn

# from sim.hwsim_ser import simulate as hwsim_simulate

# Input configuration
n = 64  # We can vary this and use it for the same configuration

size = 512

d = size
d_qkv = size
intermediate_dim = size

tile_n = 32
tile_d = 32
tile_d_qkv = 32
tile_intermediate = 32


LAYERNORM_1_0 = 1
LAYERNORM_1_1 = 2

QK_GEN = 3
V_GEN = 4

QKT = 5
SOFTMAX = 6
MUL_V = 7

OUT_PROJ = 8

RESIDUAL = 9

LAYERNORM_2 = 10

GATE_LINEAR = 11
UP_LINEAR = 12
ACT = 13
DOWN_LINEAR = 14

RESIDUAL_2 = 15


tiling_schedule = TilingSchedule(gate="mn", down="mk")

par_dispatch = 4

# ------------ Compute Bandwidths ------------
GATE_UP_COMPUTE_BW = 4096
ACT_FN_COMPUTE_BW = 4096
MULT_COMPUTE_BW = 4096
DOWN_COMPUTE_BW = 4096

channel_depth = 1
hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
sim_config = SimConfig(channel_depth=channel_depth, functional_sim=False, mock_bf16=False)


# ------------ Expert Weights (gate, up, down) ------------
linear_gate = torch.nn.Linear(d, intermediate_dim, bias=False)
linear_up = torch.nn.Linear(d, intermediate_dim, bias=False)
linear_down = torch.nn.Linear(intermediate_dim, d, bias=False)

w_gate = linear_gate.weight.T.detach().clone().contiguous()
w_up= linear_up.weight.T.detach().clone().contiguous()
w_down= linear_down.weight.T.detach().clone().contiguous()

def build_layernorm(step_graph: MultiDiGraph, input_stream, buff_front: bool, buff_end: bool, group_id, 
                    n, d_qkv, tile_n, tile_d_qkv):
    # ========================= LayerNorm =========================
    if buff_front:
        # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
        # out: [1, ] (buff: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
        front_full_buff = Bufferize(step_graph, input_stream, 2, group_id=group_id)
        front_full_streamify = Streamify(step_graph, front_full_buff, [], 2, group_id=group_id)

        input_stream = front_full_streamify

    # to avoid deadlock
    # ------- z ----------
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    z_buff = Bufferize(step_graph, input_stream, 1, group_id=group_id)
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    z_streamify = Streamify(step_graph, z_buff, [], 1, group_id=group_id)
    

    # ------- E(x) ----------
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (tile: [tile_n, tile_d_qkv])
    accum_z = Accum(
        graph=step_graph,
        input=input_stream,
        output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_n, tile_d_qkv)),
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )
    # in: [1, n//tile_n] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (tile: [tile_n, 1])
    rowsum_z = UnaryMap(
        step_graph,
        accum_z,
        map_fn.RowWiseSum(broadcast=True),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )
    mean_z = UnaryMap(
        step_graph,
        rowsum_z,
        map_fn.MulImmediate(constant=1 / d_qkv),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # in: [1, n//tile_n] (tile: [tile_n, 1])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    mean_z_repeat = RepeatStatic(
        graph=step_graph,
        input=mean_z,
        repeat_factor=d_qkv // tile_d_qkv,
        group_id=group_id,
    )

    # ------- E(x^2) ----------
    # x^2
    # in:  [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    square_z = BinaryMap(
        step_graph,
        input_stream,
        input_stream,
        map_fn.Mul(),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (tile: [tile_n, tile_d_qkv])
    accum_square_z = Accum(
        graph=step_graph,
        input=square_z,
        output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_n, tile_d_qkv)),
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # in: [1, n//tile_n] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (tile: [tile_n, 1])
    rowsum_square_z = UnaryMap(
        step_graph,
        accum_square_z,
        map_fn.RowWiseSum(broadcast=True),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )
    mean_square_z = UnaryMap(
        step_graph,
        rowsum_square_z,
        map_fn.MulImmediate(constant=1 / d_qkv),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # in: [1, n//tile_n] (tile: [tile_n, 1])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    mean_square_z_repeat = RepeatStatic(
        graph=step_graph,
        input=mean_square_z,
        repeat_factor=d_qkv // tile_d_qkv,
        group_id=group_id,
    )

    # ------- x - E(x) ----------
    # in1: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # in2: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    sub_z_mean = BinaryMap(
        step_graph,
        z_streamify,
        mean_z_repeat,
        map_fn.Add(),  # placeholder for now (should be sub)
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # ------- √(E(x^2) - E(x)^2) ----------
    # in1: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    # in2: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    # E(x)^2
    mean_z_repeat_square = BinaryMap(
        step_graph,
        mean_z_repeat,
        mean_z_repeat,
        map_fn.Mul(),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # E(x^2) - E(x)^2
    e_x_square_minus_e_x_square = BinaryMap(
        step_graph,
        mean_square_z_repeat,
        mean_z_repeat_square,
        map_fn.Add(),  # placeholder for now (should be sub)
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # 1 / √(E(x^2) - E(x)^2)
    sqrt_e_x_square_minus_e_x_square = UnaryMap(
        step_graph,
        e_x_square_minus_e_x_square,
        map_fn.Rsqrt(),
        write_back_mu=False,
        compute_bw=1024,
        group_id=group_id,
    )

    # ------- (x - E(x)) * (1 / √(E(x^2) - E(x)^2)) ----------
    # in1: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # in2: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, 1])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    div_z_mean = BinaryMap(
        step_graph,
        sub_z_mean,
        sqrt_e_x_square_minus_e_x_square,
        map_fn.Mul(),
        write_back_mu=True,
        compute_bw=1024,
        group_id=group_id,
    )

    if buff_end:
        # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
        # out: [1, ] (buff: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
        end_full_buff = Bufferize(step_graph, div_z_mean, 2, group_id=group_id)
        end_full_streamify = Streamify(step_graph, end_full_buff, [], 2, group_id=group_id)
        return end_full_streamify
        return 
    else:
        return div_z_mean

def build_prefill_attention(step_graph: MultiDiGraph, input_stream, input_stream_t):

    w_q_tensor = torch.randn(d, d_qkv)
    w_k_tensor = torch.randn(d, d_qkv)
    w_v_tensor = torch.randn(d, d_qkv)

    # To avoid deadlock
    x_buff = Bufferize(step_graph, input_stream, 2, group_id=QK_GEN)
    x_streamify = Streamify(step_graph, x_buff, [], 2, group_id=QK_GEN)

    # ========================= q =========================
    # Load w_qT
    # underlying tensor: [d, d_qkv]
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    w_qT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=input_stream,
        underlying=w_q_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
        group_id=QK_GEN,
    )

    # q = x * w_qT
    # x: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    # w_qT: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q = BinaryMapAccum(
        graph=step_graph,
        in1=x_streamify,
        in2=w_qT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QK_GEN,
    )

    # bufferzie q
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv])
    #          (tile:   [tile_n, tile_d_qkv])
    q_buff = Bufferize(step_graph, q, 2, group_id=QK_GEN)

    # ========================= k =========================
    # Load w_kT
    # underlying tensor: [d, d_qkv]
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    w_kT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=input_stream,
        underlying=w_k_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
        group_id=QK_GEN,
    )

    # k = x * w_kT
    # x: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    # w_kT: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    k = BinaryMapAccum(
        graph=step_graph,
        in1=x_streamify,
        in2=w_kT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QK_GEN,
    )

    # bufferzie k
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv])
    #          (tile:   [tile_n, tile_d_qkv])
    k_buff = Bufferize(step_graph, k, 2, group_id=QK_GEN)

    # ======================= Broadcasting q and k
    # streamify q
    # in: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q_streamify = Streamify(step_graph, q_buff, [], 2, group_id=QKT)

    # k_broadcast
    # in: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    k_repeat = RepeatRef(step_graph, k_buff, q_streamify, trigger_rank=1, group_id=QKT)

    # in: [1, n//tile_n] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    k_repeat_streamify = Streamify(step_graph, k_repeat, [], 2, group_id=QKT)

    # bufferize 1d for tensor broadcasting
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    q_buff_1d = Bufferize(step_graph, q_streamify, 1, group_id=QKT)

    # repeat
    # ref: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # in: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    q_repeat = RepeatRef(
        step_graph, q_buff_1d, k_repeat_streamify, trigger_rank=1, group_id=QKT
    )

    # in: [1, n//tile_n, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q_repeat_streamify = Streamify(step_graph, q_repeat, [], 1, group_id=QKT)

    # ========================= qkt =========================
    # qkt
    # q: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # k: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])

    k_buff_1d = Bufferize(step_graph, k_repeat_streamify, 1, group_id=QKT)
    k_streamify_1d = Streamify(step_graph, k_buff_1d, [], 1, group_id=QKT)

    qkt = BinaryMapAccum(
        graph=step_graph,
        in1=q_repeat_streamify,
        in2=k_streamify_1d,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_n), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QKT,
    )

    # ========================= softmax(qkt) =========================
    # Exp
    exp = UnaryMap(
        step_graph,
        qkt,
        map_fn.Exp(),
        write_back_mu=False,
        compute_bw=1024,
        group_id=SOFTMAX,
    )

    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (tile: [tile_n, tile_n])
    accum_exp = Accum(
        graph=step_graph,
        input=exp,
        output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_n, tile_n)),
        fn=accum_fn.Add(),
        init_fn=init_fn.Zero(shape=(tile_n, tile_n), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=1024,
        group_id=SOFTMAX,
    )
    # in: [1, n//tile_n] (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (tile: [tile_n, 1])
    elementwise_sum = UnaryMap(
        step_graph,
        accum_exp,
        map_fn.RowWiseSum(broadcast=True),
        write_back_mu=False,
        compute_bw=1024,
        group_id=SOFTMAX,
    )

    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    exp_buff1d = Bufferize(step_graph, exp, 1, group_id=SOFTMAX)

    # in: [1, n//tile_n] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, n//tile_n] (tile: [tile_n, tile_n])
    exp_streamify = Streamify(step_graph, exp_buff1d, [], 1, group_id=SOFTMAX)

    # in: [1, n//tile_n] (tile: [tile_n, 1])
    # ref: [1, n//tile_n, n//tile_n] (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, n//tile_n] (tile: [tile_n, 1])
    exp_sum_repeat = RepeatRef(
        graph=step_graph,
        input=elementwise_sum,
        ref=exp_streamify,
        group_id=SOFTMAX,
    )

    # in1: [1, n//tile_n, n//tile_n] (tile: [tile_n, tile_n])
    # in2: [1, n//tile_n, n//tile_n] (tile: [tile_n, 1])
    # out: [1, n//tile_n, n//tile_n] (tile: [tile_n, tile_n])
    softmax_qkt = BinaryMap(
        graph=step_graph,
        in1=exp_streamify,
        in2=exp_sum_repeat,
        fn=map_fn.Div(),
        write_back_mu=False,
        compute_bw=1024,
        group_id=SOFTMAX,
    )



    # ========================= v =========================
    # Load w_v (underlying: [d, d_qkv])
    # out: [1, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    load_wv = LinearOffChipLoad(
        underlying=w_v_tensor,
        stride=(1, d_qkv // tile_d_qkv),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,  # Before transposing
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        group_id=V_GEN,
    )

    # ========================= Broadcast xT =========================
    # in: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    # out: [1] (buff: [n//tile_n, d // tile_d]) (tile: [tile_n, tile_d])
    xt_buff = Bufferize(step_graph, input_stream_t, 2, group_id=V_GEN)

    # in: [1, d_qkv // tile_d_qkv] (buff: [n//tile_n, d // tile_d]) (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    xt_streamify = Streamify(step_graph, xt_buff, [d_qkv // tile_d_qkv], 2, group_id=V_GEN)

    # ========================= Broadcast V =========================
    # in: [1, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # out: [1, d_qkv // tile_d_qkv] (buff: [d // tile_d]) (tile: [tile_d_qkv, tile_d])
    w_v_buff = Bufferize(step_graph, load_wv, 1, group_id=V_GEN)

    # in: [1, d_qkv // tile_d_qkv] (buff: [d // tile_d]) (tile: [tile_d_qkv, tile_d])
    # ref: [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n] (buff: [d // tile_d]) (tile: [tile_d_qkv, tile_d])
    w_v_repeat_buff = RepeatRef(step_graph, w_v_buff, xt_streamify, 1, group_id=V_GEN)

    # in: [1, d_qkv // tile_d_qkv, n//tile_n] (buff: [d // tile_d]) (tile: [tile_d_qkv, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_d_qkv, tile_d])
    w_v_streamify = Streamify(step_graph, w_v_repeat_buff, [], 1, group_id=V_GEN)

    # To avoid deadlock as xt_streamify was used as a ref in w_v_repeat_buff with trigger_rank 1
    b_w = Bufferize(step_graph,xt_streamify,1, group_id=V_GEN)
    s_b_w = Streamify(step_graph, b_w,[],1,group_id=V_GEN)


    # ========================= vT = W_v * xT = (x * W_vT)T =========================
    # in1 (w_v): [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # in2 (xt):  [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    vt = BinaryMapAccum(
        graph=step_graph,
        in1=w_v_streamify,
        in2=s_b_w,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_d_qkv, tile_n), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=V_GEN,
    )

    # Bufferize
    # in: [1, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    # out: [1] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    vt_buff = Bufferize(step_graph, vt, 2, group_id=V_GEN)

    # ========================= a =========================
    # a = softmax(qkt) * vT
    
    # ---------- broadcast vT ----------
    # in: [1] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    # ref: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    vT_repeat_buff = RepeatRef(step_graph, vt_buff, softmax_qkt, 1, group_id=MUL_V)

    # in: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    repeat_streamify_vT = Streamify(step_graph, vT_repeat_buff, [], 2, group_id=MUL_V)

    # ---------- broadcast a ----------
    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    buff_1d_qkt = Bufferize(step_graph, softmax_qkt, 1, group_id=MUL_V)

    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_n, tile_n])
    repeat_streamify_1d_qkt = Streamify(
        step_graph, buff_1d_qkt, [d_qkv // tile_d_qkv], 1, group_id=MUL_V
    )

    
    # ---------- compute ----------
    # in1 (repeat_streamify_1d_qkt): [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_n, tile_n])
    # in2 (repeat_streamify_vT): [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    matmul_qkt_vT = BinaryMapAccum(
        graph=step_graph,
        in1=repeat_streamify_1d_qkt,
        in2=repeat_streamify_vT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=MUL_V,
    )


    return matmul_qkt_vT


def build_flashattn_prefill_attention(
    step_graph, input_stream, input_stream_t, n, d, d_qkv, tile_n, tile_d, tile_d_qkv
):
    """Same Q/K/V generation as `build_prefill_attention`, but the naive
    single-shot softmax (Exp -> Accum -> RowWiseSum -> Div) is replaced
    with the real online-softmax cascade (running max, rescale, running
    denominator, running output accumulator via `Scan`, final `TakeLast`)
    from `tests/test_flash_attention_full_cascade.py` -- see that file's
    module doc for the recurrence itself.

    Requires d_qkv == tile_d_qkv (head_dim fits in a single tile): the
    cascade's `pv = exp_term @ v` step needs one V^T tile per K-tile Scan
    step, and a multi-tile head_dim would need an extra outer loop over
    head_dim tiles that this function doesn't build.
    """
    assert d_qkv // tile_d_qkv == 1, "single head_dim tile assumption for this cascade"

    w_q_tensor = torch.randn(d, d_qkv)
    w_k_tensor = torch.randn(d, d_qkv)
    w_v_tensor = torch.randn(d, d_qkv)

    x_buff = Bufferize(step_graph, input_stream, 2, group_id=QK_GEN)
    x_streamify = Streamify(step_graph, x_buff, [], 2, group_id=QK_GEN)

    w_qT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=input_stream,
        underlying=w_q_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
        group_id=QK_GEN,
    )
    q = BinaryMapAccum(
        graph=step_graph,
        in1=x_streamify,
        in2=w_qT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QK_GEN,
    )
    q_buff = Bufferize(step_graph, q, 2, group_id=QK_GEN)

    w_kT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=input_stream,
        underlying=w_k_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
        group_id=QK_GEN,
    )
    k = BinaryMapAccum(
        graph=step_graph,
        in1=x_streamify,
        in2=w_kT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QK_GEN,
    )
    k_buff = Bufferize(step_graph, k, 2, group_id=QK_GEN)

    q_streamify = Streamify(step_graph, q_buff, [], 2, group_id=QKT)
    k_repeat = RepeatRef(step_graph, k_buff, q_streamify, trigger_rank=1, group_id=QKT)
    k_repeat_streamify = Streamify(step_graph, k_repeat, [], 2, group_id=QKT)
    q_buff_1d = Bufferize(step_graph, q_streamify, 1, group_id=QKT)
    q_repeat = RepeatRef(step_graph, q_buff_1d, k_repeat_streamify, trigger_rank=1, group_id=QKT)
    q_repeat_streamify = Streamify(step_graph, q_repeat, [], 1, group_id=QKT)
    k_buff_1d = Bufferize(step_graph, k_repeat_streamify, 1, group_id=QKT)
    k_streamify_1d = Streamify(step_graph, k_buff_1d, [], 1, group_id=QKT)

    # qkt: [1, n//tile_n, n//tile_n] (tile: [tile_n, tile_n]) -- n//tile_n
    # is a real streamed K-tile axis (one tile per K-tile-index).
    qkt = BinaryMapAccum(
        graph=step_graph,
        in1=q_repeat_streamify,
        in2=k_streamify_1d,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_n), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=QKT,
    )

    # ========================= V (single head_dim tile) =========================
    load_wv = LinearOffChipLoad(
        underlying=w_v_tensor,
        stride=(1, d_qkv // tile_d_qkv),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        group_id=V_GEN,
    )
    xt_buff = Bufferize(step_graph, input_stream_t, 2, group_id=V_GEN)
    xt_streamify = Streamify(step_graph, xt_buff, [d_qkv // tile_d_qkv], 2, group_id=V_GEN)
    w_v_buff = Bufferize(step_graph, load_wv, 1, group_id=V_GEN)
    w_v_repeat_buff = RepeatRef(step_graph, w_v_buff, xt_streamify, 1, group_id=V_GEN)
    w_v_streamify = Streamify(step_graph, w_v_repeat_buff, [], 1, group_id=V_GEN)
    b_w = Bufferize(step_graph, xt_streamify, 1, group_id=V_GEN)
    s_b_w = Streamify(step_graph, b_w, [], 1, group_id=V_GEN)

    # vt: [1, 1, n//tile_n] (tile: [tile_d_qkv, tile_n]) -- one V^T tile per
    # K-tile step, matching qkt's own n//tile_n axis one-for-one (d_qkv ==
    # tile_d_qkv means the outer head_dim axis is a trivial size-1 dim).
    vt = BinaryMapAccum(
        graph=step_graph,
        in1=w_v_streamify,
        in2=s_b_w,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_d_qkv, tile_n), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
        group_id=V_GEN,
    )

    # vt only streams once per K-tile (no query-tile axis at all) -- repeat
    # it once per query-tile, exactly like k_buff -> k_repeat ->
    # k_repeat_streamify above, so it lines up with qkt/exp_term's own
    # [n_q_tiles, n_k_tiles]-shaped stream for the pv matmul below.
    vt_buff = Bufferize(step_graph, vt, 2, group_id=V_GEN)
    v_repeat = RepeatRef(step_graph, vt_buff, q_streamify, trigger_rank=1, group_id=QKT)
    v_repeat_streamify_raw = Streamify(step_graph, v_repeat, [], 2, group_id=QKT)
    # v_repeat_streamify_raw carries an extra trivial d_qkv//tile_d_qkv=1 axis
    # (vt's own leading axis, preserved through the repeat) between the
    # query-tile and key-tile axes -- merge it away so this lines up with
    # qkt/exp_term's plain [n_q_tiles, n_k_tiles] shape.
    v_repeat_streamify = Flatten(step_graph, v_repeat_streamify_raw, min_rank=1, max_rank=2, group_id=QKT)

    # ========================= Flash-attention online-softmax cascade =========================
    n_tiles = n // tile_n
    ctr_underlying = torch.full((tile_n, 1), float(n_tiles), dtype=torch.float32)
    ctr = LinearOffChipLoad(
        underlying=ctr_underlying,
        stride=(1, 1),
        out_shape_tiled=(1,),
        tile_row=tile_n,
        tile_col=1,
        par_dispatch=1,
        group_id=SOFTMAX,
    )
    ctr_bc = Broadcast(step_graph, ctr, num_consumers=2, group_id=SOFTMAX)

    tile_dtype_qkt = qkt.stream.stream_dtype
    row_tile_dtype = Tile(tile_dtype=tile_dtype_qkt.tile_dtype, shape=(tile_n, 1))
    out_tile_dtype = Tile(tile_dtype=tile_dtype_qkt.tile_dtype, shape=(tile_n, tile_d_qkv))

    qkt_bc = Broadcast(step_graph, qkt, num_consumers=2, group_id=SOFTMAX)

    tile_rowmax = UnaryMap(
        step_graph, (qkt_bc, 0), map_fn.RowWiseMax(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX
    )

    scan_m = Scan(
        step_graph,
        in1=tile_rowmax,
        ctr=(ctr_bc, 0),
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Max(),
        init_fn=init_fn.Zero(shape=(tile_n, 1), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=1024,
        group_id=SOFTMAX,
    )
    m_next_bc = Broadcast(step_graph, (scan_m, 0), num_consumers=2, group_id=SOFTMAX)

    rescale_sub = BinaryMap(
        step_graph, (scan_m, 1), (m_next_bc, 0), map_fn.Sub(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX
    )
    rescale_old = UnaryMap(step_graph, rescale_sub, map_fn.Exp(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX)
    rescale_old_bc = Broadcast(step_graph, rescale_old, num_consumers=2, group_id=SOFTMAX)

    expterm_sub = BinaryMap(
        step_graph, (qkt_bc, 1), (m_next_bc, 1), map_fn.Sub(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX
    )
    exp_term = UnaryMap(step_graph, expterm_sub, map_fn.Exp(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX)
    exp_term_bc = Broadcast(step_graph, exp_term, num_consumers=2, group_id=SOFTMAX)

    pv = BinaryMap(
        step_graph, (exp_term_bc, 0), v_repeat_streamify, map_fn.Matmul(weight_transposed=True),
        write_back_mu=False, compute_bw=1024, group_id=MUL_V,
    )

    tile_rowsum = UnaryMap(
        step_graph, (exp_term_bc, 1), map_fn.RowWiseSum(), write_back_mu=False, compute_bw=1024, group_id=SOFTMAX
    )

    ctr_l_bc = Broadcast(step_graph, (ctr_bc, 1), num_consumers=2, group_id=SOFTMAX)

    scan_l = Scan(
        step_graph,
        in1=(rescale_old_bc, 0),
        ctr=(ctr_l_bc, 0),
        output_stream_dtype=row_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(tile_n, 1), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=1024,
        in2=tile_rowsum,
        fn2=map_fn.Add(),
        group_id=SOFTMAX,
    )
    scan_o = Scan(
        step_graph,
        in1=(rescale_old_bc, 1),
        ctr=(ctr_l_bc, 1),
        output_stream_dtype=out_tile_dtype,
        fn1=map_fn.Mul(),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=1024,
        in2=pv,
        fn2=map_fn.Add(),
        group_id=MUL_V,
    )

    # Unlike flashattn.py's port (whose downstream reshape_o_proj needed
    # TakeLast's kept extent-1 axis squeezed away with a Flatten), this
    # pipeline's Linear() already expects that trailing extent-1 axis kept
    # (matching what the replaced Accum/BinaryMapAccum's own [.., d_qkv //
    # tile_d_qkv] shape looked like) -- so TakeLast's raw output is used
    # directly, with no Flatten.
    l_final = TakeLast(step_graph, (scan_l, 0), group_id=SOFTMAX)
    o_final = TakeLast(step_graph, (scan_o, 0), group_id=MUL_V)

    attention_output = BinaryMap(
        step_graph, o_final, l_final, map_fn.Div(), write_back_mu=True, compute_bw=1024, group_id=MUL_V
    )

    return attention_output


def test_layernorm_first():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_0,
    )
    xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_1,
    )

    # ========================= Layer Norm =========================
    ln_x = build_layernorm(step_graph=step_graph, input_stream=x, buff_front=False, buff_end = True, group_id=LAYERNORM_1_0,
                           n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    ln_xt = build_layernorm(step_graph=step_graph, input_stream=xt, buff_front=False, buff_end = True, group_id=LAYERNORM_1_1,
                            n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    


    output = OffChipStore(
        graph=step_graph,
        input=ln_x,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=LAYERNORM_1_0
    )
    output_1 = OffChipStore(
        graph=step_graph,
        input=ln_xt,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=LAYERNORM_1_1
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    test_name = f"layernorm_first_two_tile_d_{tile_d}"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, 
        f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "graph.pb",
    )
    

# Unstitched version
def test_attention():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_0,
    )
    xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_1,
    )

    # ========================= Layer Norm =========================
    ln_x = build_layernorm(step_graph=step_graph, input_stream=x, buff_front=False, buff_end = True, group_id=LAYERNORM_1_0,
                           n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    ln_xt = build_layernorm(step_graph=step_graph, input_stream=xt, buff_front=False, buff_end = True, group_id=LAYERNORM_1_1,
                            n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    
    # ========================= QKV Gen & Attention =========================
    buff_ln_x  = Bufferize(step_graph, ln_x, 1, group_id=QK_GEN)
    broadcasted_ln_x = Streamify(step_graph, buff_ln_x, [d_qkv//tile_d_qkv], 1, group_id=QK_GEN)

    self_attn = build_prefill_attention(
        step_graph=step_graph,
        input_stream=broadcasted_ln_x,
        input_stream_t=ln_xt
    )


    # ========================= Attention Output Proj =========================
    out_proj = Linear(
        step_graph=step_graph,
        input=self_attn,
        weight = torch.randn(d_qkv, d),
        tile_config=LinearTileConfig(tile_n, tile_d_qkv, tile_d),
        comp_bw = GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id = OUT_PROJ
    )

    # =================== Residual Add =================
    buff_residual_x = Bufferize(step_graph, x, 2, group_id=RESIDUAL)
    residual_x = Streamify(step_graph, buff_residual_x, [], 2, group_id=RESIDUAL)

    residual_add_1 = BinaryMap(
        step_graph,
        out_proj,
        residual_x,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL
    )
    

    output = OffChipStore(
        graph=step_graph,
        input=residual_add_1,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=RESIDUAL
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    test_name = f"full_attention_tile_d_{tile_d}"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, 
        f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "graph.pb",
    )
    


def test_swiglu():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_2,
    )

    # =================== LayerNorm 2 =================
    ln_x_2 = build_layernorm(
        step_graph=step_graph,
        input_stream=x,
        buff_front=False,
        buff_end=True,
        group_id = LAYERNORM_2,
        n= n, d_qkv = d,
        tile_n = tile_n, tile_d_qkv=tile_d
    )

    # =================== MLP (Swiglu) =================
    gate = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_gate,
        tile_config=LinearTileConfig(tile_n, tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=GATE_LINEAR
    )
    up = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_up,
        tile_config=LinearTileConfig(tile_n,tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=UP_LINEAR
    )

    act_gate = UnaryMap(
        graph=step_graph,
        input=gate,
        fn=map_fn.Silu(),
        write_back_mu=False,
        compute_bw=ACT_FN_COMPUTE_BW,
        group_id=ACT
    )  # [1, B // tile_m, DIM // tile_k] (tile: [tile_m, tile_k])

    proj = BinaryMap(step_graph, act_gate, up, map_fn.Mul(), False, MULT_COMPUTE_BW, ACT)
    # [1, B // tile_m, DIM // tile_k] (tile: [tile_m, tile_k])

    down = Linear(
        step_graph=step_graph,
        input=proj,
        weight=w_down,
        tile_config=LinearTileConfig(tile_n,tile_intermediate, tile_d),
        comp_bw=DOWN_COMPUTE_BW,
        write_back_mu=True,
        par_dispatch=par_dispatch,
        group_id = DOWN_LINEAR
    )

    # =================== Residual Add =================
    buff_residual_x_2 = Bufferize(step_graph, x, 2, group_id=RESIDUAL_2)
    residual_x_2 = Streamify(step_graph, buff_residual_x_2, [], 2, group_id=RESIDUAL_2)

    residual_add_2 = BinaryMap(
        step_graph,
        down,
        residual_x_2,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL_2
    )

    output = OffChipStore(
        graph=step_graph,
        input=residual_add_2,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=RESIDUAL_2
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    test_name = f"full_swiglu_tile_d_{tile_d}"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, 
        f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "graph.pb",
    )
    

    


# Stitched Version
def test_full_decoder():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_0,
    )
    xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=LAYERNORM_1_1,
    )

    # ========================= Layer Norm =========================
    ln_x = build_layernorm(step_graph=step_graph, input_stream=x, buff_front=False, buff_end = True, group_id=LAYERNORM_1_0,
                           n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    ln_xt = build_layernorm(step_graph=step_graph, input_stream=xt, buff_front=False, buff_end = True, group_id=LAYERNORM_1_1,
                            n=n, d_qkv = d, tile_n = tile_n, tile_d_qkv=tile_d)
    
    # ========================= QKV Gen & Attention =========================
    buff_ln_x  = Bufferize(step_graph, ln_x, 1, group_id=QK_GEN)
    broadcasted_ln_x = Streamify(step_graph, buff_ln_x, [d_qkv//tile_d_qkv], 1, group_id=QK_GEN)

    self_attn = build_prefill_attention(
        step_graph=step_graph,
        input_stream=broadcasted_ln_x,
        input_stream_t=ln_xt
    )


    # ========================= Attention Output Proj =========================
    out_proj = Linear(
        step_graph=step_graph,
        input=self_attn,
        weight = torch.randn(d_qkv, d),
        tile_config=LinearTileConfig(tile_n, tile_d_qkv, tile_d),
        comp_bw = GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id = OUT_PROJ
    )

    # =================== Residual Add =================
    buff_residual_x = Bufferize(step_graph, x, 2, group_id=RESIDUAL)
    residual_x = Streamify(step_graph, buff_residual_x, [], 2, group_id=RESIDUAL)

    residual_add_1 = BinaryMap(
        step_graph,
        out_proj,
        residual_x,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL
    )

    # =================== LayerNorm 2 =================
    ln_x_2 = build_layernorm(
        step_graph=step_graph,
        input_stream=residual_add_1,
        buff_front=False,
        buff_end=True,
        group_id = LAYERNORM_2,
        n= n, d_qkv = d,
        tile_n = tile_n, tile_d_qkv=tile_d
    )

    # =================== MLP (Swiglu) =================
    gate = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_gate,
        tile_config=LinearTileConfig(tile_n, tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=GATE_LINEAR
    )
    up = Linear(
        step_graph=step_graph,
        input=ln_x_2,
        weight=w_up,
        tile_config=LinearTileConfig(tile_n,tile_d, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=UP_LINEAR
    )

    act_gate = UnaryMap(
        graph=step_graph,
        input=gate,
        fn=map_fn.Silu(),
        write_back_mu=False,
        compute_bw=ACT_FN_COMPUTE_BW,
        group_id=ACT
    )  # [1, B // tile_m, DIM // tile_k] (tile: [tile_m, tile_k])

    proj = BinaryMap(step_graph, act_gate, up, map_fn.Mul(), False, MULT_COMPUTE_BW, ACT)
    # [1, B // tile_m, DIM // tile_k] (tile: [tile_m, tile_k])

    down = Linear(
        step_graph=step_graph,
        input=proj,
        weight=w_down,
        tile_config=LinearTileConfig(tile_n,tile_intermediate,tile_d),
        comp_bw=DOWN_COMPUTE_BW,
        write_back_mu=True,
        par_dispatch=par_dispatch,
        group_id = DOWN_LINEAR
    )

    # =================== Residual Add =================
    buff_residual_x_2 = Bufferize(step_graph, residual_add_1, 2, group_id=RESIDUAL_2)
    residual_x_2 = Streamify(step_graph, buff_residual_x_2, [], 2, group_id=RESIDUAL_2)

    residual_add_2 = BinaryMap(
        step_graph,
        down,
        residual_x_2,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL_2
    )

    output = OffChipStore(
        graph=step_graph,
        input=residual_add_2,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=RESIDUAL_2
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    test_name = f"full_decoder_tile_d_{tile_d}"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph,
        f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "graph.pb",
    )


def test_full_decoder_flashattn():
    """Same shape as `test_attention()` (LayerNorm -> attention -> out_proj
    -> residual), but the naive full-attention softmax is replaced by the
    real online-softmax Scan cascade (`build_flashattn_prefill_attention`).
    Uses its own small, self-contained tile config (n=64, single-tile
    head_dim) rather than this module's shared globals, since the cascade
    requires d_qkv == tile_d_qkv (see that function's own doc) while the
    rest of this file's tests intentionally exercise multi-tile head_dim.
    """
    # Every Scan's carried state must fit in ONE 16x16 hardware tile, which
    # is why these are 16 and not something more realistic. `Select` is a
    # single-tile register, so a state spanning S hardware sub-tiles needs S
    # independent loop carries -- but the downtiler appends the state tile's
    # fold axes INSIDE the scanned axis, so sub-tiles arrive
    # `(step0: sub0..subS) (step1: sub0..subS)` and the one register chains
    # sub0->sub1->...->subS->next step's sub0. That mixes unrelated columns
    # of the head dimension into each other: the tile COUNT still works out
    # (so it drains, and no drain check notices), but the arithmetic is
    # wrong. With tile_n = head_dim = 16 the running max/denominator states
    # are [16,1] and the output accumulator is [16,16] -- one hardware tile
    # each, one loop carry each, correctly chained.
    #
    # This is not FlashAttention-specific: any Scan whose carried state
    # exceeds 16x16 hits it. The standalone cascade test
    # (tests/test_flash_attention_full_cascade.py) never did, because its
    # 4x4 tiles are a single hardware tile. Scaling this up needs the
    # scanned axis made innermost in `Downtiler::visit_scan`.
    n_local = 64
    d_local = 16
    d_qkv_local = 16
    tile_n_local = 16
    tile_d_local = 16
    tile_d_qkv_local = 16

    x_tensor = torch.randn(n_local, d_local)
    step_graph = MultiDiGraph()

    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d_local // tile_d_local, 1),
        out_shape_tiled=(n_local // tile_n_local, d_local // tile_d_local),
        tile_row=tile_n_local,
        tile_col=tile_d_local,
        par_dispatch=4,
        group_id=LAYERNORM_1_0,
    )
    xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d_local // tile_d_local, 1),
        out_shape_tiled=(n_local // tile_n_local, d_local // tile_d_local),
        tile_row=tile_n_local,
        tile_col=tile_d_local,
        par_dispatch=4,
        group_id=LAYERNORM_1_1,
    )

    ln_x = build_layernorm(step_graph=step_graph, input_stream=x, buff_front=False, buff_end=True, group_id=LAYERNORM_1_0,
                           n=n_local, d_qkv=d_local, tile_n=tile_n_local, tile_d_qkv=tile_d_local)
    ln_xt = build_layernorm(step_graph=step_graph, input_stream=xt, buff_front=False, buff_end=True, group_id=LAYERNORM_1_1,
                            n=n_local, d_qkv=d_local, tile_n=tile_n_local, tile_d_qkv=tile_d_local)

    buff_ln_x = Bufferize(step_graph, ln_x, 1, group_id=QK_GEN)
    broadcasted_ln_x = Streamify(step_graph, buff_ln_x, [d_qkv_local // tile_d_qkv_local], 1, group_id=QK_GEN)

    self_attn = build_flashattn_prefill_attention(
        step_graph, broadcasted_ln_x, ln_xt,
        n=n_local, d=d_local, d_qkv=d_qkv_local,
        tile_n=tile_n_local, tile_d=tile_d_local, tile_d_qkv=tile_d_qkv_local,
    )

    out_proj = Linear(
        step_graph=step_graph,
        input=self_attn,
        weight=torch.randn(d_qkv_local, d_local),
        tile_config=LinearTileConfig(tile_n_local, tile_d_qkv_local, tile_d_local),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=OUT_PROJ,
    )

    buff_residual_x = Bufferize(step_graph, x, 2, group_id=RESIDUAL)
    residual_x = Streamify(step_graph, buff_residual_x, [], 2, group_id=RESIDUAL)

    residual_add_1 = BinaryMap(
        step_graph,
        out_proj,
        residual_x,
        map_fn.Add(),
        False,
        MULT_COMPUTE_BW,
        group_id=RESIDUAL,
    )

    OffChipStore(
        graph=step_graph,
        input=residual_add_1,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=RESIDUAL,
    )

    step_graph = infer_broadcast(step_graph)

    test_name = "full_decoder_flashattn"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

