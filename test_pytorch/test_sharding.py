#!/usr/bin/env python3

import torch
from backends.step_export_par import shard_static_weights, flattened_to_multi_index
from graph.dim import IndexVar


def test_shard_static_weights():
    # Create index variables
    B = IndexVar("B")
    H = IndexVar("H")

    # Create a test tensor with shape [32, 128]
    tensor = torch.randn(32, 128)

    # Set up the parameters as described
    input_tensors = {"x": tensor}
    index_vars = {"x": [B, H]}
    par_config = {B: 2, H: 4}  # B=2, H=4

    # Call the sharding function
    result = shard_static_weights(input_tensors, index_vars, par_config)

    # Inspect structure
    print(f"Keys: {list(result.keys())}")
    print(f"Total shards: {len(result['x'])}")

    # Get parallelization factors for indexing
    par_factors = [par_config[B], par_config[H]]  # [2, 4]
    print(f"Parallelization factors: {par_factors}")

    # Check chunk shapes using flattened indexing
    for flat_idx, chunk in enumerate(result["x"]):
        # Convert flattened index to multi-dimensional indices
        multi_idx = flattened_to_multi_index(flat_idx, par_factors)
        print(f"Chunk {flat_idx} (indices {multi_idx}) shape: {tuple(chunk.shape)}")
        assert chunk.shape == (
            16,
            32,
        ), f"Expected (16, 32), got {tuple(chunk.shape)}"

    # Verify reconstruction equals original
    # Reconstruct by organizing shards back into 2D grid
    reconstructed_rows = []
    for i in range(par_factors[0]):  # B dimension
        row_chunks = []
        for j in range(par_factors[1]):  # H dimension
            flat_idx = i * par_factors[1] + j
            row_chunks.append(result["x"][flat_idx])
        reconstructed_rows.append(torch.cat(row_chunks, dim=1))

    reconstructed = torch.cat(reconstructed_rows, dim=0)
    print(
        f"Original: {tuple(tensor.shape)}, Reconstructed: {tuple(reconstructed.shape)}"
    )
    assert torch.allclose(
        tensor, reconstructed
    ), "Reconstructed tensor does not match original"

    # Access example using flattened index
    first_chunk = result["x"][0]  # flattened index 0 = [0, 0]
    assert torch.allclose(first_chunk, tensor[0:16, 0:32]), "First chunk [0] OK"

    print("Sharding test passed.")


def test_multi_dimensional_sharding():
    """Test sharding with different dimensional tensors"""
    print("\nTesting multi-dimensional sharding...")

    # Test 1D tensor
    B = IndexVar("B")
    tensor_1d = torch.randn(16)
    input_tensors_1d = {"x": tensor_1d}
    index_vars_1d = {"x": [B]}
    par_config_1d = {B: 4}

    result_1d = shard_static_weights(input_tensors_1d, index_vars_1d, par_config_1d)
    print(f"1D test - Total shards: {len(result_1d['x'])}")
    for i, chunk in enumerate(result_1d["x"]):
        print(f"  Chunk {i} shape: {tuple(chunk.shape)}")
        assert chunk.shape == (4,), f"Expected (4,), got {tuple(chunk.shape)}"

    # Verify 1D reconstruction
    reconstructed_1d = torch.cat(result_1d["x"], dim=0)
    assert torch.allclose(tensor_1d, reconstructed_1d), "1D reconstruction failed"

    # Test 3D tensor
    B = IndexVar("B")
    H = IndexVar("H")
    W = IndexVar("W")
    tensor_3d = torch.randn(8, 16, 32)
    input_tensors_3d = {"x": tensor_3d}
    index_vars_3d = {"x": [B, H, W]}
    par_config_3d = {B: 2, H: 2, W: 4}

    result_3d = shard_static_weights(input_tensors_3d, index_vars_3d, par_config_3d)
    par_factors_3d = [par_config_3d[B], par_config_3d[H], par_config_3d[W]]
    print(f"3D test - Total shards: {len(result_3d['x'])}")
    print(f"3D parallelization factors: {par_factors_3d}")

    for flat_idx, chunk in enumerate(result_3d["x"]):
        multi_idx = flattened_to_multi_index(flat_idx, par_factors_3d)
        print(f"  Chunk {flat_idx} (indices {multi_idx}) shape: {tuple(chunk.shape)}")
        assert chunk.shape == (4, 8, 8), f"Expected (4, 8, 8), got {tuple(chunk.shape)}"

    print("Multi-dimensional sharding test passed.")


if __name__ == "__main__":
    test_shard_static_weights()
    test_multi_dimensional_sharding()
