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
d = 512
d_qkv = 512
intermediate_dim = 512

tile_n = 32
tile_d = d
tile_d_qkv = 32
tile_intermediate = 32


QK_GEN = 1
V_GEN = 2
QKT = 3
SOFTMAX = 4
MUL_V = 5
LAYERNORM = 6
GATE_LINEAR = 7
UP_LINEAR = 8
ACT = 9
DOWN_LINEAR = 10


tiling_schedule = TilingSchedule(gate="mn", down="mk")

gate_up_linear_config = LinearTileConfig(m=tile_n, k=tile_d_qkv, n=tile_intermediate)
down_linear_config = LinearTileConfig(m=tile_n, k=tile_intermediate, n=tile_d_qkv)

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
linear_gate = torch.nn.Linear(d_qkv, intermediate_dim, bias=False)
linear_up = torch.nn.Linear(d_qkv, intermediate_dim, bias=False)
linear_down = torch.nn.Linear(intermediate_dim, d_qkv, bias=False)

w_gate = linear_gate.weight.T.detach().clone().contiguous()
w_up= linear_up.weight.T.detach().clone().contiguous()
w_down= linear_down.weight.T.detach().clone().contiguous()

def build_layernorm(step_graph: MultiDiGraph, input_stream, add_buff_front: bool, group_id):
    # ========================= LayerNorm =========================
    if add_buff_front:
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

    # in: [1] (buff: [n//tile_n, d // tile_d]) (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv] (buff: [n//tile_n, d // tile_d]) (tile: [tile_n, tile_d])
    xt_repeat_buff = RepeatStatic(
        step_graph, xt_buff, d_qkv // tile_d_qkv, group_id=V_GEN
    )

    # in: [1, d_qkv // tile_d_qkv] (buff: [n//tile_n, d // tile_d]) (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    xt_streamify = Streamify(step_graph, xt_repeat_buff, [], 2, group_id=V_GEN)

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

    # ========================= vT = W_v * xT = (x * W_vT)T =========================
    # in1 (w_v): [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # in2 (xt):  [1, d_qkv // tile_d_qkv, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    # out: [1, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    vt = BinaryMapAccum(
        graph=step_graph,
        in1=w_v_streamify,
        in2=xt_streamify,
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

    # ---------- broadcast a ----------
    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    buff_1d_qkt = Bufferize(step_graph, softmax_qkt, 1, group_id=MUL_V)

    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    repeat_buff_1d_qkt = RepeatStatic(
        step_graph, buff_1d_qkt, d_qkv // tile_d_qkv, group_id=MUL_V
    )

    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (buff: [n//tile_n]) (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_n, tile_n])
    repeat_streamify_1d_qkt = Streamify(
        step_graph, repeat_buff_1d_qkt, [], 1, group_id=MUL_V
    )

    # ---------- broadcast vT ----------
    # in: [1] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    # ref: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    vT_repeat_buff = RepeatRef(step_graph, vt_buff, softmax_qkt, 1, group_id=MUL_V)

    # in: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv, n//tile_n]) (tile: [tile_d_qkv, tile_n])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, n//tile_n] (tile: [tile_d_qkv, tile_n])
    repeat_streamify_vT = Streamify(step_graph, vT_repeat_buff, [], 2, group_id=MUL_V)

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

    div_z_mean = build_layernorm(step_graph, matmul_qkt_vT, False, LAYERNORM)
    

    return div_z_mean


# Unstitched version
def test_attention():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 0, 1),
        out_shape_tiled=(n // tile_n, d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=QK_GEN,
    )

    # ========================= Load input xT (for multiplication with V) =========================
    # Load input xT (for multiplication with V)
    # As the transpose propagation path cannot handle conflicting views,
    # simply using x will lead to an error in the hardware's compiler

    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    load_xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=V_GEN,
    )


    # ============================= Attention ===================
    div_z_mean = build_prefill_attention(step_graph, x, load_xt)
    

    output = OffChipStore(step_graph, div_z_mean, 4, group_id=LAYERNORM)

    # ========================= gold calculation =========================
    # q_tensor = torch.mm(x_tensor, w_q_tensor)  # [n, d_qkv]
    # k_tensor = torch.mm(x_tensor, w_k_tensor)  # [n, d_qkv]
    # qkt = torch.mm(q_tensor, k_tensor.T)  # [n, n]

    # softmax = nn.Softmax(dim=1)
    # gold = softmax(qkt)

    # print(f"Gold shape: {gold.shape}")

    # ================ Check whether the shapes match ================
    # print(f"Output shape: {output.get_untiled_shape()}")

    # ================ Rewrite passes ================
    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    OUTPUT_FILENAME = "elasticy_data/rebuttal/attention_layernorm"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)


    serialize(step_graph, 
        "elasticy_data/rebuttal/attention_layernorm.pb", sim_config.functional_sim)

    # ================ Simulate & Check the output ================
    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     hbm_config,
    #     sim_config,
    #     "graph.pb",
    # )

    # check_gold_tensor("output", gold)

def test_swiglu():
    
    torch.manual_seed(42)

    # ------------ Input generation ------------
    input_tensor = torch.randn(n, d_qkv)
    

    step_graph = MultiDiGraph()

    gate, up = create_gate_up_down_ops(
        step_graph=step_graph,
        input=input_tensor,
        w_gate=w_gate,
        w_up=w_up,
        tile_config=gate_up_linear_config,
        par_dispatch=par_dispatch,
        write_back_mu=False,
        comp_bw=GATE_UP_COMPUTE_BW,
        gate_id=GATE_LINEAR,
        up_id=UP_LINEAR
    )  # [1, B // tile_m, DIM // tile_k] (tile: [tile_m, tile_k])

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
        tile_config=down_linear_config,
        comp_bw=DOWN_COMPUTE_BW,
        write_back_mu=True,
        par_dispatch=par_dispatch,
        group_id = DOWN_LINEAR
    )

    output = OffChipStore(
        graph=step_graph,
        input=down,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=DOWN_LINEAR
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    OUTPUT_FILENAME = "elasticy_data/rebuttal/swiglu"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, 
        "elasticy_data/rebuttal/swiglu.pb", sim_config.functional_sim)

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     hbm_config,
    #     sim_config,
    #     "graph.pb",
    # )
    



# Stitched Version
def test_simple_decoder():
    # Input & Weight creation
    x_tensor = torch.randn(n, d)

    # Graph creation
    step_graph = MultiDiGraph()

    # ========================= Load input =========================
    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    x = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 0, 1),
        out_shape_tiled=(n // tile_n, d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=QK_GEN,
    )

    # ========================= Load input xT (for multiplication with V) =========================
    # Load input xT (for multiplication with V)
    # As the transpose propagation path cannot handle conflicting views,
    # simply using x will lead to an error in the hardware's compiler

    # underlying tensor: [n,d]
    # out: [1, n//tile_n, d // tile_d] (tile: [tile_n, tile_d])
    load_xt = LinearOffChipLoad(
        underlying=x_tensor,
        stride=(d // tile_d, 1),
        out_shape_tiled=(n // tile_n, d // tile_d),
        tile_row=tile_n,
        tile_col=tile_d,
        par_dispatch=4,
        group_id=V_GEN,
    )


    # ============================= Attention ===================
    div_z_mean = build_prefill_attention(step_graph, x, load_xt)
    
    gate = Linear(
        step_graph=step_graph,
        input=div_z_mean,
        weight=w_gate,
        tile_config=LinearTileConfig(tile_n, tile_d_qkv, tile_intermediate),
        comp_bw=GATE_UP_COMPUTE_BW,
        write_back_mu=False,
        par_dispatch=par_dispatch,
        group_id=GATE_LINEAR
    )
    up = Linear(
        step_graph=step_graph,
        input=div_z_mean,
        weight=w_up,
        tile_config=LinearTileConfig(tile_n,tile_intermediate, tile_d_qkv),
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
        tile_config=down_linear_config,
        comp_bw=DOWN_COMPUTE_BW,
        write_back_mu=True,
        par_dispatch=par_dispatch,
        group_id = DOWN_LINEAR
    )

    output = OffChipStore(
        graph=step_graph,
        input=down,
        par_dispatch=par_dispatch,
        store_file_name="output",
        group_id=DOWN_LINEAR
    )

    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    test_name = "simple_decoder"
    OUTPUT_FILENAME = f"elasticy_data/rebuttal/{test_name}"
    save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"], add_timestamp=False)

    serialize(step_graph, 
        f"elasticy_data/rebuttal/{test_name}.pb", sim_config.functional_sim)

    # cycles, duration_ms, duration_s = simulate(
    #     step_graph,
    #     False,  # logging
    #     hbm_config,
    #     sim_config,
    #     "graph.pb",
    # )
    
