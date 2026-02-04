# HWSIM Bluespec

This is a classic Bluespec SystemVerilog (BSV) project that demonstrates:
- Module design with interfaces
- Testbench creation
- Verilog generation
- Simulation and testing
  
## Prerequisites

1. **Build Ramulator2** (required for memory simulation):
   ```bash
   cd ramulator2
   mkdir build && cd build
   cmake ..
   make -j$(nproc)
   cd ../..
   ```
## Running Tests

### Run All Tests

To run all available tests:

```bash
make auto_tests
```

This will:
- Automatically discover all test modules in the codebase (`module mk*(Test);`)
- Run each test via `LC_ALL=C LANG=C make lightning TOPFILE=... TOPMODULE=...`
- Apply a per-test timeout (default 4 minutes; can be overridden in BSV)
- Generate per-test output files in `build/test_results/`
- Report pass/fail status for each test

### Run Specific Tests

To run only tests from a given file and/or module substring:

```bash
./run_tests.sh ReconfigurabilityTest.bsv
./run_tests.sh "" mkReconfigurabilityTest
```

To list discovered tests without running:

```bash
python3 ./run_tests.py --list
```

### Per-test annotations (in BSV)

Near the test module declaration you can add:

- `[expect_failure]`: the test is considered **PASS** iff it exits with a non-zero code
- `[timeout_minutes=<minutes>]`: override the timeout for that specific test (floats allowed)

Example:

```bsv
// [expect_failure]
// [timeout_minutes=6]
module mkMyTest(Test);
  ...
endmodule
```

### Test Output / Logs

Test results are stored in the `build/test_results/` directory:
- `{ModuleName}__{file}.out`: Standard output from the test
- `{ModuleName}__{file}.err`: Standard error from the test
- `results.json` (when run with `--write-json`)

## CI (GitHub Actions)

The workflow in `.github/workflows/tests.yml` runs the full test suite on a self-hosted runner
with the label `hwsim-bluespec`. When tests fail, the job summary lists the failing tests and
`build/test_results/` is uploaded as an artifact for inspection.

## Configuration

The system can be configured through various parameters defined in `src/Parameters.bsv`:
- Number of PCUs
- Input/output port counts
- Memory system parameters
- Interconnect configuration

## Memory System Integration

The project integrates with Ramulator2 for realistic memory system simulation:
- Supports various DRAM standards (DDR4, DDR5, HBM, etc.)
- Configurable memory controllers and schedulers
- Performance analysis and trace recording

## Troubleshooting

- If `bsc` command is not found, ensure Bluespec is properly installed and in your PATH
- If compilation fails, check that all imports are correct
- For simulation issues, ensure all dependencies are satisfied
- For Verilog simulation, ensure you have a Verilog simulator installed (iverilog, vcs, etc.) 
