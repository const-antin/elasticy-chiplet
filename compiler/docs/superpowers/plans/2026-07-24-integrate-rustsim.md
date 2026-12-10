# Integrate Rust Simulator Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Integrate the copied rustsim Rust simulator into the main hwsim crate's build system as a unified single-crate project.

**Architecture:** The rustsim code is currently at `src/hwsim/rustsim/src/`. We'll flatten this to `src/hwsim/rustsim/` by promoting the src contents up one level, create a `mod.rs` that re-exports all modules, add it to the parent module, and integrate the three binary targets into the main Cargo.toml.

**Tech Stack:** Rust 2021 edition, Cargo, existing hwsim dependencies (dam, pyo3, prost, serde, etc.)

## Global Constraints

- No subrepositories or git modules
- Single unified crate (not a workspace)
- All rustsim modules should be accessible as `crate::rustsim::*` or similar
- Three binary targets (pnr, emit_mixtral_export_dots, parse_smallermixtral_export) must be buildable
- Preserve all dependencies from rustsim/Cargo.toml (already identical to main)
- No proto conflicts: main Cargo.toml uses prost-build, rustsim also uses prost (compatible)

---

## File Structure

**Files to reorganize:**
- `src/hwsim/rustsim/src/` → promote contents to `src/hwsim/rustsim/`
  - `build_sim.rs`, `dispatch_graphs.rs`, `hwsim.rs`, `overlap.rs`, etc. move up one level
  - `hwsim/` subdirectory (contains ~14 modules) moves up as `src/hwsim/rustsim/hwsim/`
  - `bin/` directory moves up as `src/hwsim/rustsim/bin/`

**Files to create:**
- `src/hwsim/rustsim/mod.rs` — module file that re-exports all rustsim public API

**Files to modify:**
- `src/hwsim/mod.rs` — add `pub mod rustsim;`
- `Cargo.toml` — add three `[[bin]]` targets for pnr, emit_mixtral_export_dots, parse_smallermixtral_export
- `build.rs` — optional: verify no conflicts or duplicate proto handling needed

**Files to remove:**
- `src/hwsim/rustsim/Cargo.toml` (no longer needed; we're using the main Cargo.toml)
- `src/hwsim/rustsim/build.rs` (no longer needed; we're using the main build.rs)

---

## Tasks

### Task 1: Flatten rustsim source structure

**Files:**
- Move: `src/hwsim/rustsim/src/` contents up to `src/hwsim/rustsim/`
- Remove: `src/hwsim/rustsim/src/` directory after move
- Remove: `src/hwsim/rustsim/Cargo.toml`
- Remove: `src/hwsim/rustsim/build.rs`

**Interfaces:**
- Consumes: Nothing
- Produces: Flattened directory structure with all .rs files at `src/hwsim/rustsim/` and subdirectories (`hwsim/`, `bin/`) present

- [ ] **Step 1: Move all .rs files from src/hwsim/rustsim/src/ to src/hwsim/rustsim/**

```bash
cd src/hwsim/rustsim/
mv src/*.rs . 2>/dev/null || true
```

- [ ] **Step 2: Move subdirectories (hwsim, bin, proto_driver, build_sim) from src/ to parent**

```bash
cd src/hwsim/rustsim/
mv src/hwsim . 2>/dev/null || true
mv src/bin . 2>/dev/null || true
mv src/proto_driver . 2>/dev/null || true
mv src/build_sim . 2>/dev/null || true
```

- [ ] **Step 3: Remove the now-empty src/ directory and other cleanup files**

```bash
cd src/hwsim/rustsim/
rm -rf src/ Cargo.toml build.rs
```

- [ ] **Step 4: Verify structure**

Run: `ls -la src/hwsim/rustsim/ | grep -E "\.rs$|^d"`

Expected: See `build_sim.rs`, `dispatch_graphs.rs`, `overlap.rs`, `hwsim.rs`, etc. at top level, plus directories `hwsim/`, `bin/`, `proto_driver/`, `build_sim/`

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "refactor: flatten rustsim source structure into src/hwsim/rustsim/"
```

---

### Task 2: Create rustsim mod.rs with public re-exports

**Files:**
- Create: `src/hwsim/rustsim/mod.rs`

**Interfaces:**
- Consumes: Flattened rustsim module files (build_sim.rs, dispatch_graphs.rs, etc.)
- Produces: `src/hwsim/rustsim/mod.rs` that re-exports all 13 public modules from rustsim lib.rs, plus conditional test module

- [ ] **Step 1: Create mod.rs with all public module declarations**

Create `src/hwsim/rustsim/mod.rs` with contents:

```rust
pub mod build_sim;
pub mod dispatch_graphs;
pub mod overlap;
pub mod hwsim;
pub mod proto_driver;
pub mod simple_step_perf_parser;
pub mod mixtral_moe_graph;
pub mod smallermixtral_export_parse;
pub mod my_parallel_gemms;
pub mod kernel_oc_kernel;
pub mod par_gemm;
pub mod pb_pnr;
pub mod phased_pnr;

#[cfg(test)]
mod prepack_df_sim_graph_examples;
```

- [ ] **Step 2: Verify the file exists and has correct content**

Run: `head -20 src/hwsim/rustsim/mod.rs`

Expected: See all 13 `pub mod` declarations

- [ ] **Step 3: Commit**

```bash
git add src/hwsim/rustsim/mod.rs
git commit -m "feat: add mod.rs to expose rustsim public API"
```

---

### Task 3: Add rustsim module to main hwsim module

**Files:**
- Modify: `src/hwsim/mod.rs`

**Interfaces:**
- Consumes: `src/hwsim/rustsim/mod.rs` (the public module interface)
- Produces: `src/hwsim/mod.rs` updated to include `pub mod rustsim;`

- [ ] **Step 1: Add rustsim to src/hwsim/mod.rs**

Current content (from earlier read):
```rust
pub mod types;
#[path = "hwsim-df/mod.rs"]
pub mod hwsim_df;
pub mod scalar;
pub mod passes;
pub mod dot;
pub mod analyses;
pub mod optimizers;
pub mod graph;
pub mod proto;
```

Update to:
```rust
pub mod types;
#[path = "hwsim-df/mod.rs"]
pub mod hwsim_df;
pub mod scalar;
pub mod passes;
pub mod dot;
pub mod analyses;
pub mod optimizers;
pub mod graph;
pub mod proto;
pub mod rustsim;
```

- [ ] **Step 2: Verify the file was updated**

Run: `grep "pub mod rustsim" src/hwsim/mod.rs`

Expected: See `pub mod rustsim;`

- [ ] **Step 3: Run cargo check to verify module loading**

Run: `cargo check --lib 2>&1 | head -30`

Expected: No errors about missing `rustsim` module. May have other unrelated warnings.

- [ ] **Step 4: Commit**

```bash
git add src/hwsim/mod.rs
git commit -m "feat: add rustsim module to hwsim"
```

---

### Task 4: Add three binary targets to Cargo.toml

**Files:**
- Modify: `Cargo.toml`

**Interfaces:**
- Consumes: Existing `Cargo.toml` structure, rustsim binary source files at `src/hwsim/rustsim/bin/*.rs`
- Produces: `Cargo.toml` with three new `[[bin]]` sections for pnr, emit_mixtral_export_dots, parse_smallermixtral_export

- [ ] **Step 1: Read current Cargo.toml to find insertion point**

The binaries will be added after the `[package]` section but before or after `[dependencies]`. Typically they go near the end, after `[features]` or `[build-dependencies]`.

- [ ] **Step 2: Add bin targets to Cargo.toml**

Add the following after `[build-dependencies]` section:

```toml
[[bin]]
name = "pnr"
path = "src/hwsim/rustsim/bin/pnr.rs"

[[bin]]
name = "emit_mixtral_export_dots"
path = "src/hwsim/rustsim/bin/emit_mixtral_export_dots.rs"

[[bin]]
name = "parse_smallermixtral_export"
path = "src/hwsim/rustsim/bin/parse_smallermixtral_export.rs"
```

- [ ] **Step 3: Verify Cargo.toml syntax**

Run: `cargo metadata --format-version 1 > /dev/null && echo "OK" || echo "FAILED"`

Expected: OK

- [ ] **Step 4: Check that binaries are recognized**

Run: `cargo build --bin pnr 2>&1 | head -5`

Expected: Binary builds or fails with code errors (not config errors). If it fails, verify with `cargo build --bins` to see all recognized bins.

- [ ] **Step 5: Commit**

```bash
git add Cargo.toml
git commit -m "feat: add three binary targets from rustsim"
```

---

### Task 5: Verify full build and integration

**Files:**
- No modifications; verification only
- Test: `cargo build` (full build including lib and binaries)

**Interfaces:**
- Consumes: All previous tasks' changes
- Produces: Successful cargo build output, verified module structure

- [ ] **Step 1: Clean any stale build artifacts**

Run: `cargo clean`

- [ ] **Step 2: Build library and all binaries**

Run: `cargo build --all-targets 2>&1 | tee build.log`

Expected: `Finished dev [unoptimized + debuginfo] target(s)` message. No compilation errors.

If there are errors, investigate:
- Check for naming conflicts in module paths
- Verify no duplicate module declarations
- Check for unresolved imports in rustsim code

- [ ] **Step 3: Verify binaries exist**

Run: `ls -lh target/debug/pnr target/debug/emit_mixtral_export_dots target/debug/parse_smallermixtral_export 2>&1`

Expected: All three binaries present, sizes >100KB (not tiny stubs)

- [ ] **Step 4: Run a quick sanity check on one binary**

Run: `./target/debug/pnr --help 2>&1 | head -5 || ./target/debug/pnr 2>&1 | head -5`

Expected: Either help text or usage error (indicates binary is runnable, not a build artifact issue)

- [ ] **Step 5: Verify library can be used as a crate**

Run: `cargo test --lib 2>&1 | head -20`

Expected: Test discovery finds tests from hwsim crate. May be "no tests found" or may run existing tests.

- [ ] **Step 6: Commit (or note that no new changes, only verification)**

Run: `git status`

If nothing changed: no commit needed.

---

## Summary

After these 5 tasks:
- ✅ rustsim code is fully integrated into `src/hwsim/rustsim/` module
- ✅ Three binary targets are buildable: `cargo build --bin pnr`, etc.
- ✅ All rustsim modules are accessible as `crate::rustsim::module_name`
- ✅ Single unified crate with no subrepositories or workspace complexity
- ✅ Main Cargo.toml is the single source of truth for all dependencies and targets
