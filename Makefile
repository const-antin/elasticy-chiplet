.PHONY: submodules submodules-remote doctor step-tl-proto step-perf-install example-protos flow flow-compile flow-pnr flow-elasticy test-mixtral-timeshare

submodules:
	./scripts/bootstrap.sh

# Advance hwsim + elasticy to latest on their .gitmodules branch= (not step_tl)
submodules-remote: submodules
	git submodule update --remote hwsim elasticy
	./scripts/bootstrap.sh

doctor:
	@echo "python3: $$(python3 --version 2>&1 || true)"
	@echo "pytest: $$(python3 -m pytest --version 2>&1 || echo 'install pytest / use conda env from step_tl/environment.yml')"
	@echo "cargo: $$(cargo --version 2>&1 || echo 'Rust/cargo not found')"
	@echo "bsc: $$(command -v bsc 2>/dev/null || echo 'Bluespec bsc not in PATH')"

# Generate Python protobuf stubs under step_tl/src/proto (requires protoc on PATH)
step-tl-proto:
	@test -d step_tl/step_perf_ir/proto || (echo "error: step_tl/step_perf_ir/proto missing — init/update the step_tl submodule" >&2; exit 1)
	cd step_tl/step_perf_ir/proto && mkdir -p ../../src/proto && \
		protoc --python_out=../../src/proto/ graph.proto ops.proto datatype.proto func.proto

# maturin develop requires an active venv; this path does not — build a cp311 wheel and pip-install it.
step-perf-install:
	cd step_tl/step-perf && maturin build -i python3.11 && \
		python3.11 -m pip install --force-reinstall target/wheels/step_perf-*-cp311-*.whl

# STeP graphs in example/programs -> protobuf under example/out (needs step_tl conda env / deps; run step-tl-proto if src/proto is empty)
example-protos:
	@ROOT=$$(pwd); \
	export PYTHONPATH="$$ROOT/step_tl/src:$$ROOT/step_tl/src/step_py:$$ROOT/step_tl/src/sim:$$ROOT/step_tl/src/proto:$${PYTHONPATH:-}"; \
	python3 scripts/build_example_protos.py

# End-to-end flow (default program: tiny_linear)
PROGRAM ?= tiny_linear
SEED ?= 42

flow:
	python3 scripts/run_flow.py $(PROGRAM) --seed $(SEED)

flow-compile:
	python3 scripts/run_flow.py $(PROGRAM) -c --seed $(SEED)

flow-pnr:
	python3 scripts/run_flow.py $(PROGRAM) -p --seed $(SEED)

flow-elasticy:
	python3 scripts/run_flow.py $(PROGRAM) -e --seed $(SEED)

# Smaller Mixtral MoE timeshare tests (serialize → graph.pb; add PYTEST_ARGS='--mixtral-hw-serialize' for hex export)
test-mixtral-timeshare:
	python3 -m pytest tests/test_smaller_mixtral_timeshare.py -s $(PYTEST_ARGS)
