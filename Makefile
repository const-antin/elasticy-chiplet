.PHONY: submodules doctor

submodules:
	git submodule update --init --recursive

doctor:
	@echo "python3: $$(python3 --version 2>&1 || true)"
	@echo "pytest: $$(python3 -m pytest --version 2>&1 || echo 'install pytest / use conda env from step_tl/environment.yml')"
	@echo "cargo: $$(cargo --version 2>&1 || echo 'Rust/cargo not found')"
	@echo "bsc: $$(command -v bsc 2>/dev/null || echo 'Bluespec bsc not in PATH')"
