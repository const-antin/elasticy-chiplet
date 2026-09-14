import torch
from typing import Dict, List
import sympy as sp
import numpy as np
import os


def generate_k_hot_select(
    batch: int,
    per_branch: List[int],
    top_k: int,
) -> torch.Tensor:
    """
    Build a ``[batch, len(per_branch)]`` k-hot select tensor.

    Each row is a k-hot vector with exactly ``top_k`` ones (one token's expert
    selection), and column ``j`` holds exactly ``per_branch[j]`` ones (the load
    routed to branch ``j``). This mirrors the select tensor consumed by the Rust
    ``FlatPartition`` / ``FlatReassemble`` operators, which read the ``.npy`` as
    ``i64`` and treat any nonzero entry as "selected"; the returned tensor is
    therefore ``torch.int64`` so it round-trips through ``np.save`` correctly.

    ``len(per_branch)`` is the size of the innermost dimension (number of
    branches / experts).

    The matrix is realized greedily: each row claims the ``top_k`` branches with
    the largest remaining capacity (the standard Gale-Ryser construction), which
    produces a valid assignment whenever one exists.

    It's deterministic (no randomness) — good for reproducible sim inputs,
    matching the style of the surrounding generators.
    Later, if we want randomness, we can add an optional generator/seed to
    shuffle tie-breaking.
    """
    num_branches = len(per_branch)
    assert top_k >= 0, f"top_k must be non-negative, got {top_k}"
    assert num_branches >= top_k, (
        f"len(per_branch)={num_branches} must be >= top_k={top_k}; a row cannot "
        f"select {top_k} distinct branches out of {num_branches}"
    )
    assert sum(per_branch) == batch * top_k, (
        f"sum(per_branch)={sum(per_branch)} must equal batch*top_k=" f"{batch * top_k}"
    )
    for j, cap in enumerate(per_branch):
        assert 0 <= cap <= batch, (
            f"per_branch[{j}]={cap} is out of range; each branch can be selected "
            f"at most once per row, so it must be in [0, batch={batch}]"
        )

    select = torch.zeros((batch, num_branches), dtype=torch.int64)
    remaining = list(per_branch)
    for row in range(batch):
        # Pick the top_k branches with the most remaining capacity. Ties break
        # toward the lower branch index for determinism.
        chosen = sorted(range(num_branches), key=lambda j: (-remaining[j], j))[:top_k]
        for j in chosen:
            select[row, j] = 1
            remaining[j] -= 1

    assert all(r == 0 for r in remaining), (
        f"could not realize a k-hot matrix for the given per_branch load: "
        f"leftover capacity {remaining}"
    )
    return select


def k_hot_to_indices(select: torch.Tensor, top_k: int) -> torch.Tensor:
    """
    Convert a [B, num_branches] k-hot tensor into a [B, top_k] tensor
    containing the selected column indices for each row.

    Example:
        select = tensor([
            [0, 1, 0, 1],
            [1, 0, 1, 0],
        ])

        output = tensor([
            [1, 3],
            [0, 2],
        ])
    """
    assert (
        select.ndim == 2
    ), f"select must have shape [B, num_branches], got {tuple(select.shape)}"

    nonzero_per_row = (select != 0).sum(dim=1)
    assert torch.all(nonzero_per_row == top_k), (
        f"each row must contain exactly {top_k} nonzero entries, "
        f"but got {nonzero_per_row.tolist()}"
    )

    return (select != 0).nonzero(as_tuple=False)[:, 1].reshape(select.shape[0], top_k)
