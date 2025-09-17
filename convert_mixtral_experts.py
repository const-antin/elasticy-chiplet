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
    for idx, row in enumerate(expert_indices):
        st = 0 if idx < len(expert_indices) - 1 else 1
        print("st: ", st)

        onehot = torch.zeros(num_experts, dtype=torch.uint8)
        onehot[row] = 1
        # Convert to a single integer (bit vector)
        bitstr = ''.join(str(int(b)) for b in onehot.flip(0))  # MSB first
        hexstr = f"{int(bitstr, 2):0{(num_experts + 3)//4}x}"

        # Append ST as 2-digit hex (8-bit)
        st_hex = f"{st:02x}"
        f.write(hexstr + st_hex + "\n")
print()

with open("expert_selection_onehot.hex", "w") as f:
    for idx_o, row in enumerate(expert_indices):
        
        for idx_i, col in enumerate(row):
            st = 0
            if idx_i + 1 == len(row):
                st = 1
                if idx_o + 1 == len(expert_indices):
                    st = 2

            print("st: ", st)

            onehot = torch.zeros(num_experts, dtype=torch.uint8)
            onehot[col] = 1  # Only one position set
            # Convert to a single integer (bit vector)
            bitstr = ''.join(str(int(b)) for b in onehot.flip(0))  # MSB first
            hexstr = f"{int(bitstr, 2):0{(num_experts + 3)//4}x}"

            # Append ST as 2-digit hex (8-bit)
            st_hex = f"{st:02x}"
            f.write(hexstr + st_hex + "\n")