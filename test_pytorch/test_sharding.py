#!/usr/bin/env python3

import torch
from backends.step_par.tensor_sharding import (
    shard_static_weights,
    flattened_to_multi_index,
)
from graph.dim import IndexVar


def test_shard_static_weights():
    """Test static weight tensor sharding with 2D parallelization.

    Capability tested:
        Tests the ability to shard a 2D tensor (32x128) into chunks based on
        parallelization configuration along both dimensions. This verifies that
        static weights can be correctly distributed across parallel processing
        units.

    Verification method:
        1. Shards a 2D tensor using parallelization config (B=2, H=4) into 8 chunks
        2. Verifies each chunk has the expected shape (16x32)
        3. Reconstructs the original tensor by concatenating all chunks
        4. Validates reconstruction matches the original using torch.allclose()
        5. Spot-checks first chunk against expected slice of original tensor
    """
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
    """Test sharding functionality across different tensor dimensionalities.

    Capability tested:
        Tests the generalizability of the sharding function to handle tensors
        of varying dimensionality (1D and 3D). This verifies that the sharding
        algorithm correctly handles edge cases beyond the common 2D tensor case.

    Verification method:
        1D case (tensor shape: 16):
            - Shards tensor with parallelization factor B=4 into 4 chunks
            - Verifies each chunk has shape (4,)
            - Reconstructs original by concatenating all chunks along dim=0
            - Validates reconstruction matches original using torch.allclose()

        3D case (tensor shape: 8x16x32):
            - Shards tensor with parallelization config (B=2, H=2, W=4) into 16 chunks
            - Verifies each chunk has shape (4, 8, 8)
            - Uses flattened_to_multi_index to map flat indices to 3D grid positions
            - Validates all chunks have correct shapes
    """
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
