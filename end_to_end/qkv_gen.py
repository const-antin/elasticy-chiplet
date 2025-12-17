import torch
from networkx import MultiDiGraph

from step_py.ops import *
from step_py.functions import map_fn, map_accum_fn


def projection(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    proj_matrix: torch.Tensor,
    tile_n: int,
    model_config,
    sim_config,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """
    Assume tiled N
    - input: [1,1,1]          (tile: [M,K])
    - weight: [1,1,N//tile_n] (tile: [K,tile_n])]
        - proj_matrix: [K, N]
    - out: [1,1,N//tile_n] (tile: [M, tile_n])
    """
    K, N = proj_matrix.shape

    # input:  [1,1,1]           (tile: [M,K])
    # output: [1,1,N//tile_n]   (tile: [M,K])
    repeated_inputs = [
        RepeatStatic(
            graph=step_graph,
            input=Flatten(step_graph, in_i, 0, 1),
            repeat_factor=N // tile_n,
        )
        for in_i in inputs
    ]

    # output: [1,1,N//tile_n]   (tile: [K,tile_n])
    weight = OffChipLoad(
        underlying=proj_matrix,
        stride=(1, 1),
        out_shape_tiled=(1, N // tile_n),
        tile_row=K,
        tile_col=tile_n,
        par_dispatch=sim_config["par_dispatch"],
        mock_bf16=sim_config["mock_bf16"],
    )

    # in1:  [1,1,N//tile_n]   (tile: [M,K])
    # in2:  [1,1,N//tile_n]   (tile: [K,tile_n])
    # out:  [1,1,N//tile_n]   (tile: [M,tile_n])
    return [
        BinaryMap(
            graph=step_graph,
            in1=repeated_input,
            in2=weight,
            fn=map_fn.Matmul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["matmul"],
        )
        for repeated_input in repeated_inputs
    ]


def qkv_gen(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    q_proj: torch.Tensor,
    k_proj: torch.Tensor,
    v_proj: torch.Tensor,
    cos: torch.Tensor,
    sin: torch.Tensor,
    model_config,
    sim_config,
) -> Tuple[List[Union[StepOps, Tuple[StepOps, int]]], ...]:
    """
    Docstring for qkv_gen

    Args:
    - inputs: 4 x [1,1,1] (tile: [16,HID])
    """
    # For now, just return a list of stream of shape []
    q = []
    k = []
    v = []
    # [1,1,1] [16,HID] => [1,1,N_HEAD] [16,HEAD] => (retile_col) [1,1] [16,N_HEAD*HEAD] => [1,16] [1,N_HEAD*HEAD] => [1,16,N_HEAD] [1,HEAD] => [1,16] [N_HEAD,HEAD]
    # [1,16] [N_HEAD,HEAD] => [1,16,2] [N_HEAD,HEAD//2] => (retile_col) [1,16] [N_HEAD,HEAD]

    # ---------- proj ----------
    # [16,HID] => [16,N_HEAD*HEAD]
    # input:   4x [1,1,1]       (tile: [16,HID])
    # out: (q) 4x [1,1,N_HEAD]  (tile: [16,HEAD])
    #      (k) 4x [1,1,N_KV_HEAD]  (tile: [16,HEAD])
    q_proj_stream = projection(
        step_graph, inputs, q_proj, model_config.head_dim, model_config, sim_config
    )
    k_proj_stream = projection(
        step_graph, inputs, k_proj, model_config.head_dim, model_config, sim_config
    )
    v_proj_stream = projection(
        step_graph, inputs, v_proj, model_config.head_dim, model_config, sim_config
    )

    # ---------- view ----------
    # [16,N_HEAD*HEAD] => [16,N_HEAD,HEAD]
    # input:  4x [1,1,N_HEAD]  (tile: [16,HEAD])
    # output: 4x [1,16,1,1]    (tile: [N_HEAD,HEAD])

    # ---------- transpose ----------
    # [batch,seq,n_head,head_dim] => [batch,head_dim,seq,n_head]
    # However, during inference, seq=1. Therefore, the tiled inner two dimensions will be
    # n_head, head_dim in both cases. Therefore, it gets cancelled out.

    # RMS norm

    # rotary embedding

    return q, k, v
