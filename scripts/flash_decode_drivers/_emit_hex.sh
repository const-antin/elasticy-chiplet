#!/usr/bin/env bash
# Emit the dfsim reader hex for the current pb. `pnr --dfsim-only` does this as a
# side effect; it also runs a sim we do not want, so cap it hard.
set -u
HWSIM_DF_SIM_TIMEOUT_SECS=1 cargo run -q --bin pnr -- \
  --pb examples/flash_decode_region_c${FD_CHUNKS:-2}.pb \
  --out-dir /tmp/fd_l4_pnr --dfsim-only 2>&1 | tail -3
