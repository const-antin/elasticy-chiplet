import numpy as np
import torch

expert_selection_file = "expert_selection_mixtral.npz"

expert_indices_npz = np.load(expert_selection_file)
expert_indices = torch.from_numpy(
    expert_indices_npz["data"]
)  # [B, n_activated_experts]

for row in expert_indices:
    print(",".join([str(x.item()) for x in row]))

max_expert_id = int(torch.max(expert_indices).item())
num_experts = max_expert_id + 1

with open("expert_selection.hex", "w") as f:
    for row in expert_indices:
        onehot = torch.zeros(num_experts, dtype=torch.uint8)
        onehot[row] = 1
        # Convert to a single integer (bit vector)
        bitstr = ''.join(str(int(b)) for b in onehot.flip(0))  # MSB first
        hexstr = f"{int(bitstr, 2):0{(num_experts + 3)//4}x}"
        f.write(hexstr + "\n")

with open("expert_selection_onehot.hex", "w") as f:
    for row in expert_indices:  # idx must be a single integer
        for col in row:
            onehot = torch.zeros(num_experts, dtype=torch.uint8)
            onehot[col] = 1  # Only one position set
            # Convert to a single integer (bit vector)
            bitstr = ''.join(str(int(b)) for b in onehot.flip(0))  # MSB first
            hexstr = f"{int(bitstr, 2):0{(num_experts + 3)//4}x}"
            f.write(hexstr + "\n")