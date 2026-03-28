from step_py.ops import *
from step_py.functions import map_fn, init_fn, map_accum_fn, accum_fn
from networkx import MultiDiGraph
from rewrite.broadcast import infer_broadcast
from utils.draw_graph import save_graph_format
from sim import SimConfig, simulate, HBMConfig
from utils.gold_checking import check_gold_tensor

# from sim.hwsim_ser import simulate as hwsim_simulate


def test_attention():
    # Input configuration
    n = 64  # We can vary this and use it for the same configuration
    d = 128
    d_qkv = 128

    tile_n = 32
    tile_d = d
    tile_d_qkv = 32

    # Input & Weight creation
    x_tensor = torch.randn(n, d)
    w_q_tensor = torch.randn(d, d_qkv)
    w_k_tensor = torch.randn(d, d_qkv)
    w_v_tensor = torch.randn(d, d_qkv)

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
    )

    # ========================= q =========================
    # Load w_qT
    # underlying tensor: [d, d_qkv]
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    w_qT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=x,
        underlying=w_q_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
    )

    # q = x * w_qT
    # x: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    # w_qT: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q = BinaryMapAccum(
        graph=step_graph,
        in1=x,
        in2=w_qT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )

    # bufferzie q
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv])
    #          (tile:   [tile_n, tile_d_qkv])
    q_buff = Bufferize(step_graph, q, 2)

    # ========================= k =========================
    # Load w_kT
    # underlying tensor: [d, d_qkv]
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d]
    # out: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    w_kT = LinearOffChipLoadRef(
        graph=step_graph,
        ref=x,
        underlying=w_k_tensor,
        stride=(1, d // tile_d),
        out_shape_tiled=(d_qkv // tile_d_qkv, d // tile_d),
        tile_row=tile_d,
        tile_col=tile_d_qkv,
        par_dispatch=4,
        transposed=True,
        trigger_rank=2,
    )

    # k = x * w_kT
    # x: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_n, tile_d])
    # w_kT: [1, n//tile_n, d_qkv // tile_d_qkv, d // tile_d] (tile: [tile_d_qkv, tile_d])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    k = BinaryMapAccum(
        graph=step_graph,
        in1=x,
        in2=w_kT,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_d_qkv), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )
    # bufferzie k
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv])
    #          (tile:   [tile_n, tile_d_qkv])
    k_buff = Bufferize(step_graph, k, 2)

    # ======================= Broadcasting q and k
    # streamify q
    # in: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q_streamify = Streamify(step_graph, q_buff, [], 2)

    # k_broadcast
    # in: [1] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # ref: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    k_repeat = RepeatRef(step_graph, k_buff, q_streamify, trigger_rank=1)

    # in: [1, n//tile_n] (buffer: [n//tile_n, d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    k_repeat_streamify = Streamify(step_graph, k_repeat, [], 2)
    # bufferize 1d for tensor broadcasting
    # in: [1, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    q_buff_1d = Bufferize(step_graph, q_streamify, 1)

    # repeat
    # ref: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # in: [1, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    q_repeat = RepeatRef(step_graph, q_buff_1d, k_repeat_streamify, trigger_rank=1)

    # in: [1, n//tile_n, n//tile_n] (buff: [d_qkv // tile_d_qkv]) (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    q_repeat_streamify = Streamify(step_graph, q_repeat, [], 1)

    # ========================= qkt =========================
    # qkt
    # q: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # k: [1, n//tile_n, n//tile_n, d_qkv // tile_d_qkv] (tile: [tile_n, tile_d_qkv])
    # out: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    qkt = BinaryMapAccum(
        graph=step_graph,
        in1=q_repeat_streamify,
        in2=k_repeat_streamify,
        fn=map_accum_fn.Matmul(weight_transposed=True),
        init_fn=init_fn.Zero(shape=(tile_n, tile_n), dtype=Float32()),
        rank=1,
        write_back_mu=True,
        compute_bw=1024,
    )

    output = OffChipStore(step_graph, qkt, 4)

    # ========================= softmax(qkt) =========================
    # in: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # out: [1, n//tile_n, n//tile_n]  (tile: [tile_n, tile_n])
    # exp = UnaryMap(step_graph, qkt, map_fn.Exp(), compute_bw=1024)

    # # in:
    # accum_exp = Accum(
    #     graph=step_graph,
    #     input=exp,
    #     output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_n, tile_n)),
    #     fn=accum_fn.Add(),
    #     init_fn=init_fn.Zero(shape=(tile_n, tile_n), dtype=Float32()),
    #     accum_rank=1,
    #     write_back_mu=True,
    #     compute_bw=1024,
    # )

    # ========================= Load input xT (for multiplication with V) =========================
    # Load input xT (for multiplication with V)
    # As the transpose propagation path cannot handle conflicting views,
    # simply using x will lead to an error in the hardware's compiler
    # x_for_v = LinearOffChipLoadRef(

    # )

    # ========================= v =========================
    # Load w_v

    # vT = W_v * xT = (x * W_vT)T

    # bufferize

    # streamify

    # ========================= a =========================
    # a = softmax(qkt) * vT

    # ========================= z =========================

    # gold calculation
    q_tensor = torch.mm(x_tensor, w_q_tensor)  # [n, d_qkv]
    k_tensor = torch.mm(x_tensor, w_k_tensor)  # [n, d_qkv]
    qkt = torch.mm(q_tensor, k_tensor.T)  # [n, n]
    gold = qkt
    # ================ Check whether the shapes match ================

    print(f"Gold shape: {gold.shape}")
    print(f"Output shape: {output.get_untiled_shape()}")

    # ================ Rewrite passes ================
    step_graph = infer_broadcast(step_graph)

    # ================ Print the STeP Graph ================
    # OUTPUT_FILENAME = "elasticy_attention"
    # save_graph_format(step_graph, OUTPUT_FILENAME, ["svg", "png"])

    # ================ Simulate & Check the output ================

    hbm_config = HBMConfig(64, 32, 2, 2, 1, 14)
    sim_config = SimConfig(channel_depth=None, functional_sim=True, mock_bf16=False)

    cycles, duration_ms, duration_s = simulate(
        step_graph,
        False,  # logging
        hbm_config,
        sim_config,
        "graph.pb",
    )

    check_gold_tensor("output", gold)
