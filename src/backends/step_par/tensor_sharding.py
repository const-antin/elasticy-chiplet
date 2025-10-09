from typing import Dict, List

import torch
from graph.dim import IndexVar


def flattened_to_multi_index(flattened_idx: int, par_factors: List[int]) -> List[int]:
    """
    Convert a flattened index to multi-dimensional indices.

    Args:
        flattened_idx: The flattened index
        par_factors: List of parallelization factors for each dimension

    Returns:
        List of multi-dimensional indices
    """
    indices = []
    remaining_idx = flattened_idx

    for i in range(len(par_factors)):
        # Calculate the product of all subsequent dimensions
        stride = 1
        for j in range(i + 1, len(par_factors)):
            stride *= par_factors[j]

        # Get the index for this dimension
        dim_idx = remaining_idx // stride
        indices.append(dim_idx)
        remaining_idx = remaining_idx % stride

    return indices


def shard_static_weights(
    input_tensors: Dict[str, torch.Tensor],
    index_vars: Dict[str, List[IndexVar]],
    par_config: Dict[IndexVar, int],
) -> Dict[str, List[torch.Tensor]]:
    """Shard static weight tensors for parallel execution across multiple processing units.

    This function partitions input tensors into smaller chunks (shards) based on the
    parallelization configuration. Each dimension of a tensor is divided according to
    its associated index variable's parallelization factor, enabling distributed
    computation across parallel hardware units.

    Args:
        input_tensors: Dictionary mapping tensor names to their PyTorch tensors.
            These are typically static weights from a neural network model.
        index_vars: Dictionary mapping tensor names to lists of IndexVars that
            correspond to each dimension of the tensor. The order of IndexVars
            matches the tensor's dimension order.
        par_config: Dictionary mapping each IndexVar to its parallelization factor,
            indicating how many chunks that dimension should be divided into.

    Returns:
        Dictionary mapping tensor names to flat lists of sharded tensors. Each tensor
        is divided into (par_factor_dim0 * par_factor_dim1 * ... * par_factor_dimN)
        chunks stored in row-major (flattened) order. Use flattened_to_multi_index()
        to convert flat indices to multi-dimensional grid positions.

    Example:
        >>> B = IndexVar("B")
        >>> H = IndexVar("H")
        >>> tensor = torch.randn(32, 128)
        >>> input_tensors = {"weight": tensor}
        >>> index_vars = {"weight": [B, H]}
        >>> par_config = {B: 2, H: 4}  # 2x4 = 8 total shards
        >>> result = shard_static_weights(input_tensors, index_vars, par_config)
        >>> len(result["weight"])  # 8 chunks
        8
        >>> result["weight"][0].shape  # Each chunk is (16, 32)
        torch.Size([16, 32])
    """
    sharded_tensor_list: Dict[str, List[torch.Tensor]] = {}

    for key, tensor in input_tensors.items():
        index_variables: List[IndexVar] = index_vars[key]
        par_factors: List[int] = [
            par_config[index_var] for index_var in index_variables
        ]

        # Calculate chunk sizes for each dimension
        tensor_shape = list(tensor.shape)
        chunk_sizes = []
        for i, par_factor in enumerate(par_factors):
            if i < len(tensor_shape):
                chunk_size = tensor_shape[i] // par_factor
                chunk_sizes.append(chunk_size)
            else:
                # If there are more par_factors than dimensions, use 1
                chunk_sizes.append(1)

        # Create shards for each dimension
        # We'll create a flat list where sharded_tensor_list[key][flattened_index] = tensor_chunk
        current_shards = [tensor]

        for dim_idx, (par_factor, chunk_size) in enumerate(
            zip(par_factors, chunk_sizes)
        ):
            if dim_idx >= len(tensor_shape):
                break

            new_shards = []
            for shard in current_shards:
                for shard_idx in range(par_factor):
                    start_idx = shard_idx * chunk_size
                    end_idx = start_idx + chunk_size

                    # Create slice for this dimension
                    slices = [slice(None)] * len(shard.shape)
                    slices[dim_idx] = slice(start_idx, end_idx)

                    # Extract the chunk
                    chunk = shard[tuple(slices)]
                    new_shards.append(chunk)

            current_shards = new_shards

        # Store as a flat 1D list - the shards are already in the correct order
        # The flattened index can be calculated as: sum(i * prod(par_factors[j+1:]) for j, i in enumerate(indices))
        sharded_tensor_list[key] = current_shards

    return sharded_tensor_list
