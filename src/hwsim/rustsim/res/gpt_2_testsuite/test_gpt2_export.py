import torch
from transformers import AutoConfig
from transformers.models.gpt2.modeling_gpt2 import GPT2Block
from torch.export import export, Dim
from typing import Dict, List

import numpy as np

from backends.hop import SimConfig, reconstruct_numpy, simulate
from backends.step import StepConfig
from backends.step_export import lower_exported_to_step
from backends.export_utils import export_process
from step.datatype.value import f32


def simulate_gpt2_decode_dynamic(output_list: List[str]):
    """
    [Test Spec]
    Model: GPT2
    Graph capture: torch.export
    Mode: Decode
    Simulate: O
    Multi-layer Cycle: X
    """

    """
    Step 1: Load model configuration (no weights)
    """
    model_name = "openai-community/gpt2"
    config = AutoConfig.from_pretrained(model_name)
    config._attn_implementation = "sdpa"
    model = GPT2Block(config, 0)
    model.eval()  # Ensure no dropout/random behavior

    """
    Step 2: Prepare dummy inputs matching input shape
    """

    batch_size, seq_length, hidden_size, head_size = (
        6,
        7,
        config.hidden_size,
        config.num_attention_heads,
    )
    dummy_key = torch.randn(batch_size, head_size, seq_length, hidden_size // head_size)
    dummy_value = torch.randn(
        batch_size, head_size, seq_length, hidden_size // head_size
    )
    layer_past = (dummy_key, dummy_value)
    dummy_input = torch.randn(batch_size, 1, hidden_size)

    dynamic_shapes = {
        "hidden_states": {0: Dim("batch")},
        "layer_past": (
            {0: Dim("batch"), 2: Dim("seq_len")},
            {0: Dim("batch"), 2: Dim("seq_len")},
        ),
    }

    exported_program = export(
        model, (dummy_input,), {"layer_past": layer_past}, dynamic_shapes=dynamic_shapes
    )

    gm = exported_program.graph_module  # Get FX GraphModule

    """
    Step 5: (Optional) Save Graph Representation
    """
    updated_gm = export_process(
        gm,
        output_list,
        replace_symbols=[],
        remove_sym_size=True,
        remove_to_copy=True,
    )

    # lower_exported_to_step(
    #     gm=updated_gm,
    #     config=StepConfig(dtype=f32(), simulate=None),
    #     decode=True,
    #     save_input_graph=["png"],
    #     save_step_graph=True,
    # )

    """
    Step 5: Save inputs & Run simulation
    """

    # print("\nNamed Parameters")
    # named_params = dict(model.named_parameters())
    # for name, param in named_params.items():
    #     print(f"{name}: {param.shape}")

    named_params = dict(model.named_parameters())
    input_dict: Dict[int, torch.Tensor] = {
        0: named_params["attn.c_attn.bias"],
        1: named_params["attn.c_attn.weight"],
        2: named_params["attn.c_proj.bias"],
        3: named_params["attn.c_proj.weight"],
        4: named_params["mlp.c_fc.bias"],
        5: named_params["mlp.c_fc.weight"],
        6: named_params["mlp.c_proj.bias"],
        7: named_params["mlp.c_proj.weight"],
        8: named_params["ln_1.weight"],
        9: named_params["ln_1.bias"],
        10: named_params["ln_2.weight"],
        11: named_params["ln_2.bias"],
        12: dummy_input,
    }

    input_id = 12
    for idx, tensor in input_dict.items():
        np.save(f"Input_{str(idx)}.npy", tensor.detach().numpy())

    prefill_len = [4, 8, 20, 5, 9, 11]
    dummy_key = [
        torch.randn(head_size, prefill_len[i], hidden_size // head_size)
        for i in range(batch_size)
    ]
    dummy_value = [
        torch.randn(head_size, prefill_len[i], hidden_size // head_size)
        for i in range(batch_size)
    ]

    k_cache_id = 13
    v_cache_id = 14
    for idx, tensor in enumerate(dummy_key):
        np.save(f"Input_{str(k_cache_id)}_{str(idx)}.npy", tensor.detach().numpy())

    for idx, tensor in enumerate(dummy_value):
        np.save(f"Input_{str(v_cache_id)}_{str(idx)}.npy", tensor.detach().numpy())

    sim_output_ids = [226]
    simconfig = SimConfig(
        input_json=[],
        input_numpy=list(range(12)) + [input_id, k_cache_id, v_cache_id],
        weight_numpy=list(range(12)),
        per_user_nodes=[k_cache_id, v_cache_id],
        users=len(prefill_len),
        outputs=sim_output_ids,
        cycle=None,
    )

    step_graph = lower_exported_to_step(
        gm=updated_gm,
        config=StepConfig(dtype=f32(), cycle=None),
        decode=True,
        save_input_graph=["png"],
        save_step_graph=True,
    )

    simulate(step_graph, simconfig)

    input_for_gold = [dummy_input[i : (i + 1), :, :] for i in range(batch_size)]
    dummy_key_for_gold = [
        tensor.view(1, head_size, prefill_len[i], hidden_size // head_size)
        for i, tensor in enumerate(dummy_key)
    ]
    dummy_value_for_gold = [
        tensor.view(1, head_size, prefill_len[i], hidden_size // head_size)
        for i, tensor in enumerate(dummy_value)
    ]
    final_gold = None
    for i in range(batch_size):
        gold = model(
            input_for_gold[i],
            layer_past=(dummy_key_for_gold[i], dummy_value_for_gold[i]),
        )
        if final_gold is None:
            final_gold = gold[0]
        else:
            final_gold = torch.cat((final_gold, gold[0]), 0)

    output_from_sim = reconstruct_numpy(sim_output_ids[0], delete_npy=False)
    if np.allclose(final_gold.detach().numpy(), output_from_sim, rtol=1e-4, atol=1e-6):
        print("Congratulations! Test passed!")
    else:
        print("Test failed...")
        print("Output (Gold)")
        print(final_gold)
        print(final_gold.shape)
        print()

        print("Simulated")
        print(output_from_sim)
        print(output_from_sim.shape)


# Run the function to export the graph
# exported_program = capture_graph_with_gpt2_export()
# capture_decode_graph_export(["png"])
# test_simulate_attn_decode_export()
# capture_gpt2_prefill_dynamic(["png"])
simulate_gpt2_decode_dynamic(["png"])
