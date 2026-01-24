# HWSIM Bluespec

## Test Status
[![bluespec-tests](https://github.com/const-antin/hwsim-bluespec/actions/workflows/tests.yml/badge.svg?branch=feature/preempt-with-handshake-system-test)](https://github.com/const-antin/hwsim-bluespec/actions/workflows/tests.yml)

## Prerequisites

- Bluespec SystemVerilog (BSV) compiler
- C++ compiler (for DPI components)
- CMake (for Ramulator2 build)

## Building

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

### Common Issues

1. **Build failures**: Ensure Ramulator2 is built first
2. **Test timeouts**: Increase the default `--timeout` in `.github/workflows/tests.yml` (CI),
   or add a per-test `[timeout_minutes=...]` annotation in the BSV test module.

## Contributing

When adding new tests:
1. Create a new BSV file in the `test/` directory
2. Define a test module with the `Test` interface (e.g. `module mkMyTest(Test); ... endmodule`)
3. The test will be automatically discovered by `run_tests.py` / `run_tests.sh`
