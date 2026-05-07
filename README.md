# elasticy-integrated

Meta-repository that pins **[step_tl](step_tl/)** (STeP in Python, branch `hwsim`), **[hwsim](hwsim/)** (branch `feature/parallel-downtiler-with-placer`), and **[elasticy](elasticy/)** (branch `feature/throughput_focused` — latest remote branch whose tip was authored by Nathan Sobotka, `nsobotka`, at the time this was updated) in one workspace.

## Clone and update

```bash
git clone --recurse-submodules git@github.com:<you>/elasticy-integrated.git
cd elasticy-integrated
```

If you already cloned without submodules:

```bash
git submodule update --init --recursive
```

Or use `make submodules` from this directory.

To move **hwsim** and **elasticy** to the latest commit on their tracked branches (see [`.gitmodules`](.gitmodules)):

```bash
git submodule update --init --recursive
git submodule update --remote hwsim elasticy
```

## Pinned revisions (update when you have a known-good triple)

Record new SHAs here whenever you bump submodules so results stay reproducible.

| Submodule | Branch | Commit (at integration time) |
|-----------|--------|------------------------------|
| `step_tl` | `hwsim` | `c31ae27985ecb5c5e8f394b47239435ba9ebb719` |
| `hwsim` | `feature/parallel-downtiler-with-placer` | `e50675eba8251c2cd714f1aa2de904dec77d2bbe` |
| `elasticy` | `feature/throughput_focused` | `951f1c0d85d3b1bcb526529cba6d11083eada981` |

## Artifact flow

STeP builds a program graph and runs simulation; it can emit a protobuf graph (often named `graph.pb` in tests) in the **current working directory**. The repo’s own scripts sometimes copy that file next to `hwsim` for downstream use (see `step_tl/gen_test_suit.sh`).

```mermaid
flowchart LR
  step_tl[step_tl_STeP]
  graph_pb[graph_pb_and_hex]
  hwsim[hwsim_Rust]
  elasticy[elasticy_BSV]
  step_tl --> graph_pb
  graph_pb --> hwsim
  hwsim --> elasticy
```

**Note:** In the current trees, `hwsim` is primarily a **Rust library with tests** that build `ProgramGraph` via the **Hop** crate; there is no `main` binary in this repo that obviously loads `graph.pb`. Treat `graph.pb` as the STeP-side serialized IR; wiring protobuf deserialization into `hwsim` (or using Hop’s loaders, if provided) is part of the next integration step once you confirm the expected format with the team.

## Entry points (from STeP `hwsim` branch)

- [`step_tl/tests/test_elasticy.py`](step_tl/tests/test_elasticy.py) — attention / layer norm style graph; calls `simulate(..., "graph.pb")` (writes `graph.pb` under the process CWD when that path is used).
- [`step_tl/simple_test_hwsim/gen_kernels.py`](step_tl/simple_test_hwsim/gen_kernels.py) — smaller kernels; uses `sim.hwsim_ser.serialize` / `HWSimConfig` to emit `.pb` files (paths in the script are hard-coded to a developer machine; adjust for your layout).

## Prerequisites (by submodule)

### step_tl

- Use Conda from [`step_tl/environment.yml`](step_tl/environment.yml) (Python 3.12 and pinned pip deps).
- Put `step_py` on `PYTHONPATH`. Upstream [`step_tl/setup.sh`](step_tl/setup.sh) is a starting point; a reliable pattern is:

  ```bash
  cd step_tl
  export PYTHONPATH="$(pwd)/src:$(pwd)/src/step_py:$(pwd)/src/sim:$(pwd)/src/proto:${PYTHONPATH:-}"
  ```

- Run tests with `pytest` from that environment, for example:

  ```bash
  pytest tests/test_elasticy.py::test_attention -q
  ```

### hwsim

- Rust toolchain (`cargo`).
- **Private Git dependency:** `Hop` is fetched over SSH (`ssh://git@github.com/stanford-ppl/Hop.git`, branch `program-graph`). Your SSH agent must be able to read that repo.
- If Cargo’s built-in Git fetch fails but `git clone` works, enable Git CLI fetch in Cargo ([`net.git-fetch-with-cli`](https://doc.rust-lang.org/cargo/reference/config.html#netgit-fetch-with-cli)), for example in `~/.cargo/config.toml`:

  ```toml
  [net]
  git-fetch-with-cli = true
  ```

- Build / test:

  ```bash
  cd hwsim
  cargo build
  cargo test
  ```

### elasticy

- Bluespec (`bsc` in `PATH`), plus build Ramulator2 as in [`elasticy/README.md`](elasticy/README.md).
- Run tests: `make auto_tests` from the `elasticy` root (see upstream README for details).

## Scripts

- [`scripts/bootstrap.sh`](scripts/bootstrap.sh) — `git submodule update --init --recursive` from the meta-repo root.

## Co-simulation (next step)

Once all three trees build on your machine and you can produce `graph.pb` from STeP, decide whether the next milestone is **offline verification only** or **RTL / cycle-accurate co-simulation** with Elasticy; that choice drives glue code and CI.
