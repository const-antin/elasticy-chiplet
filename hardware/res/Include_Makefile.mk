# Force a consistent C locale to avoid "illegal byte sequence" on macOS
export LC_ALL=C
export LANG=C

# ================================================================
# BSV/Verilog build environment with optional BDPI support
# FAST BUILD VERSION
# ================================================================
TUTORIAL ?= .
RESOURCES_DIR ?= $(TUTORIAL)/res
TOPLANG ?= BSV
ifeq ($(TOPLANG),BSV)
SRC_EXT=bsv
else ifeq ($(TOPLANG),BH)
SRC_EXT=bs
else
SRC_EXT=TOPLANG_NOT_DEFINED
endif

CC ?= clang

# Detect OS for linker selection (lld not available on macOS/Xcode clang)
OS := $(shell uname -s)
ifeq ($(OS),Darwin)
	LLD_FLAG :=
else
	LLD_FLAG := -fuse-ld=lld
endif

# Ensure GHC RTS stack is large for all bsc invocations (including children)
export GHCRTS ?= -K3G

TOPFILE ?= src/Top.$(SRC_EXT)
TOPMODULE ?= mkTop
NPROC := $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)

# Derive BLUESPECDIR from bsc location if not set
BLUESPECDIR ?= $(shell dirname $$(dirname $$(which bsc)))/lib

# ---------- BDPI toggle ----------
BDPI ?= 0                  # set to 1 to enable fast C backend
BDPI_C_SRC ?=              # e.g. src/BankedMemory/c_mem.c
BDPI_OBJ ?=                # e.g. c_mem.o

BDPI := 1
BDPI_SRCS := $(wildcard dpi/*.c)

# Extra defs passed to bsc compile/link (for -D BDPI_MEM)
BSC_DEFS :=
ifeq ($(PIPELINE_ALUS),1)
  override BSC_DEFS += -D PIPELINE_ALUS
endif

# Backend selection excludes the unused implementation before dependency discovery.
MEMORY_BACKEND ?= $(if $(findstring USE_CACHE_MEMORY,$(BSC_DEFS)),cache,pmu)
ifeq ($(MEMORY_BACKEND),cache)
  override BSC_DEFS += -D USE_CACHE_MEMORY
else ifneq ($(MEMORY_BACKEND),pmu)
  $(error MEMORY_BACKEND must be pmu or cache)
endif

# ifeq ($(BDPI),1)
#   ifeq ($(BDPI_C_SRC),)
#     $(error When BDPI=1 you must set BDPI_C_SRC=path/to/c_mem.c and BDPI_OBJ=object.o)
#   endif
#   ifeq ($(BDPI_OBJ),)
#     $(error When BDPI=1 you must set BDPI_OBJ=name.o)
#   endif
#   $(info Using C Memory)
#   BSC_DEFS += -D BDPI_MEM
#   BDPI_INCLUDE ?= $(BLUESPECDIR)/Include
#   BDPI_CFLAGS  ?= -fPIC -O3 -I$(BDPI_INCLUDE)
# endif
ifneq ($(BDPI),1)
  $(info Using BlueSpec Memory)
endif

# ================================================================
# BUILD MODE CONFIGURATIONS
# ================================================================

# FASTEST MODE (for rapid iteration)
BSC_COMP_FLAGS_FASTEST = -no-warn-action-shadowing -aggressive-conditions -show-range-conflict \
	-parallel-sim-link $(NPROC) -cpp +RTS -K3G -RTS -Xc "-lm" \
	-steps-max-intervals 10000000000 -sched-dot -show-schedule -cpp

BSC_LINK_FLAGS_FASTEST = -parallel-sim-link $(NPROC) -Xc "-lm" -Xc++ "-O0" -Xl "$(LLD_FLAG)" +RTS -K3G -RTS -cpp +RTS -K3G -RTS

# FAST MODE (recommended for development)
BSC_COMP_FLAGS_FAST = -keep-fires -aggressive-conditions -no-warn-action-shadowing \
	-parallel-sim-link $(NPROC) -cpp +RTS -K3G -RTS -Xc "-lm" \
	-steps-max-intervals 10000000000 -sched-dot -show-schedule

BSC_LINK_FLAGS_FAST = -keep-fires -parallel-sim-link $(NPROC) -Xc "-lm" -Xl "$(LLD_FLAG)" -cpp +RTS -K3G -RTS

# DEBUG MODE (your original flags - slow but full featured)
BSC_COMP_FLAGS_DEBUG = -keep-fires -aggressive-conditions -no-warn-action-shadowing \
	-check-assert -parallel-sim-link $(NPROC) -cpp +RTS -K3G -RTS \
	-show-range-conflict -show-schedule -Xc "-lm" -steps-max-intervals 10000000000 \
	-v -show-stats -sched-dot

BSC_LINK_FLAGS_DEBUG = -keep-fires -parallel-sim-link $(NPROC) -Xc "-lm" -show-stats -Xl "$(LLD_FLAG)" -cpp +RTS -K3G -RTS

# DEFAULT TO FAST MODE
BSC_COMP_FLAGS ?= $(BSC_COMP_FLAGS_FAST)
BSC_LINK_FLAGS ?= $(BSC_LINK_FLAGS_FASTEST)

# VERILOG COMPILATION FLAGS (without Bluesim-specific options)
BSC_VERILOG_FLAGS = -aggressive-conditions -no-warn-action-shadowing \
	-show-range-conflict -steps-max-intervals 100000000000 +RTS -K3G -RTS -cpp

# NOTE: some tests keep helper packages under `test/` (e.g. `MultipleMetaNodes_Imports.bsv`),
# so include `test/` in the package search path as well.
# We include all `test/**` directories so tests can live in a tree mirroring `src/`.
BSC_PATHS = -p $(shell find src test -type d | tr '\n' ':'):$(shell find bsc-contrib/Libraries -type d 2>/dev/null | tr '\n' ':'):$(RESOURCES_DIR):+
V_SIM ?= verilator

# ================================================================
# QUICK BUILD TARGETS
# ================================================================

.PHONY: lightning
lightning: BSC_COMP_FLAGS = $(BSC_COMP_FLAGS_FASTEST)
lightning: BSC_LINK_FLAGS = $(BSC_LINK_FLAGS_FASTEST)
lightning: $(info === LIGHTNING MODE: Ultra-fast build ===)
lightning: b_all

.PHONY: dev  
dev: BSC_COMP_FLAGS = $(BSC_COMP_FLAGS_FAST)
dev: BSC_LINK_FLAGS = $(BSC_LINK_FLAGS_FAST)
dev: $(info === DEV MODE: Fast development build ===)
dev: b_all

.PHONY: debug
debug: BSC_COMP_FLAGS = $(BSC_COMP_FLAGS_DEBUG)
debug: BSC_LINK_FLAGS = $(BSC_LINK_FLAGS_DEBUG)
debug: $(info === DEBUG MODE: Full debugging (slow) ===)
debug: b_all

# Make 'dev' the default
.PHONY: default
default: dev

# ================================================================
# Bluesim
# ================================================================
# Build key derived from TOPFILE: include full path (slashes → underscores)
# so that identically-named files in different directories get distinct build dirs
# (e.g. ctx1/PackedConfigs.bsv vs fused/PackedConfigs.bsv).
TOPFILE_BASE = $(subst /,_,$(basename $(TOPFILE)))

# All build artifacts live under this directory.
BUILD_ROOT ?= build
# Include all preprocessor options: BSC does not track macro changes in .bo freshness.
MEMORY_BUILD_KEY := $(shell python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:12])' "$(BSC_DEFS)")

# Build directory names based on source file and module
B_SIM_BUILD_DIR ?= $(BUILD_ROOT)/bluesim/$(MEMORY_BACKEND)_$(MEMORY_BUILD_KEY)/$(TOPFILE_BASE)_$(TOPMODULE)
V_BUILD_DIR ?= $(BUILD_ROOT)/verilog/$(MEMORY_BACKEND)_$(MEMORY_BUILD_KEY)/$(TOPFILE_BASE)_$(TOPMODULE)
V_RTL_DIR ?= $(V_BUILD_DIR)/rtl
BIN_DIR ?= $(BUILD_ROOT)/bin/$(MEMORY_BACKEND)_$(MEMORY_BUILD_KEY)
BUILD_DIR ?= $(B_SIM_BUILD_DIR)

B_SIM_DIRS = -simdir "$(B_SIM_BUILD_DIR)" -bdir "$(B_SIM_BUILD_DIR)" -info-dir "$(B_SIM_BUILD_DIR)"
B_SIM_EXE = $(BIN_DIR)/$(TOPMODULE)_b_sim

# BDPI objects and flags (must be after build directories are defined)
BDPI_OBJS := $(patsubst %.c,$(B_SIM_BUILD_DIR)/%.o,$(BDPI_SRCS))
BDPI_CFLAGS ?= -fPIC -O1 -std=c11 -I$(BLUESPECDIR)/Include -Idpi

# BDPI object compilation pattern rule
ifeq ($(BDPI),1)
$(B_SIM_BUILD_DIR)/%.o : %.c
	@mkdir -p $(dir $@)
	$(CC) -c $(BDPI_CFLAGS) $< -o $@
endif

.PHONY: b_all
b_all: b_compile b_link b_sim

# ================================================================
# Schedule function splitting (ARM64 linker fix + parallel compile)
# BSC compiles model_*.cxx via the CXX wrapper, which detects large
# model files, splits the schedule function, compiles parts in parallel,
# and combines them with ld -r. Transparent to the rest of the build.
# ================================================================
BSC_CXX_WRAPPER = $(RESOURCES_DIR)/bsc_cxx_wrapper.sh

BSC_BASE = bsc -Xcpp -Wno-invalid-pp-token -u -sim $(B_SIM_DIRS) $(BSC_COMP_FLAGS) $(BSC_DEFS) $(BSC_PATHS)
BSC_SINGLE = bsc -Xcpp -Wno-invalid-pp-token -sim $(B_SIM_DIRS) $(BSC_COMP_FLAGS) $(BSC_DEFS) $(BSC_PATHS)

.PHONY: b_compile
b_compile:
	mkdir -p "$(B_SIM_BUILD_DIR)" "$(BIN_DIR)"
	@BSC_DEFS='$(BSC_DEFS)' python3 "$(RESOURCES_DIR)/validate_program.py" "$(TOPFILE)"
	@echo "=== Generating dependency graph ==="
	@BSC_DEFS='$(BSC_DEFS)' BSC_PATHS='$(BSC_PATHS)' python3 "$(RESOURCES_DIR)/gen_bsv_deps.py" "$(B_SIM_BUILD_DIR)" "$(TOPFILE)" src test --top $(TOPMODULE) > "$(B_SIM_BUILD_DIR)/bsv_deps.mk"
	@echo "=== Dependency graph written to $(B_SIM_BUILD_DIR)/bsv_deps.mk ==="
	@echo "=== Compiling with dependency-aware parallelism ==="
	@$(MAKE) -j$(NPROC) -f "$(B_SIM_BUILD_DIR)/bsv_deps.mk" 'BSC_CMD=$(BSC_SINGLE)' all
	@echo "=== Top-level: $(TOPMODULE) ==="
	$(BSC_BASE) -g $(TOPMODULE) "$(TOPFILE)"
	@echo "Compiling finished"

.PHONY: b_compile_mono
b_compile_mono:
	mkdir -p "$(B_SIM_BUILD_DIR)" "$(BIN_DIR)"
	@echo Compiling for Bluesim ...
	bsc -Xcpp -Wno-invalid-pp-token -u -sim $(B_SIM_DIRS) $(BSC_COMP_FLAGS) $(BSC_DEFS) $(BSC_PATHS) -g $(TOPMODULE) "$(TOPFILE)"
	@echo Compiling for Bluesim finished

BSC_LD_OBJS := $(foreach o,$(BDPI_OBJS),-Xl $(o))

.PHONY: b_link
b_link: $(BDPI_OBJS)
	@echo Linking for Bluesim ...
	CXX="$(BSC_CXX_WRAPPER)" bsc -e $(TOPMODULE) -sim -o "$(B_SIM_EXE)" $(B_SIM_DIRS) \
	    $(BSC_LINK_FLAGS) $(BSC_DEFS) $(BSC_PATHS) $(BSC_LD_OBJS)
	@# On some setups bsc writes the launcher to -o, but the .so to CWD.
	@# Ensure the runtime-shared object sits next to the launcher in $(BIN_DIR).
	@if [ -f "$(notdir $(B_SIM_EXE)).so" ] && [ ! -f "$(B_SIM_EXE).so" ]; then \
	  echo "Moving $(notdir $(B_SIM_EXE)).so -> $(B_SIM_EXE).so"; \
	  mv "$(notdir $(B_SIM_EXE)).so" "$(B_SIM_EXE).so"; \
	fi
ifeq ($(OS),Darwin)
	@codesign --sign - --force "$(B_SIM_EXE).so" 2>/dev/null || true
	@codesign --sign - --force "$(B_SIM_EXE)" 2>/dev/null || true
endif
	@echo Linking for Bluesim finished

# Interpose pthread_create to give Bluesim worker threads a 64MB stack
# (Bluesim's default 512KB overflows on large designs). Cross-platform:
#   macOS  -> .dylib + DYLD_INSERT_LIBRARIES (Apple clang, -arch flags)
#   Linux  -> .so    + LD_PRELOAD            (gcc/clang, -shared -fPIC)
STACKFIX_SRC := $(TUTORIAL)/dpi/stackfix.c
ifeq ($(OS),Darwin)
  STACKFIX_EXT    := dylib
  STACKFIX_CFLAGS := -shared -arch arm64e -arch arm64
  STACKFIX_LIBS   := -lpthread
  STACKFIX_LD_VAR := DYLD_INSERT_LIBRARIES
else
  STACKFIX_EXT    := so
  STACKFIX_CFLAGS := -shared -fPIC
  STACKFIX_LIBS   := -lpthread -ldl
  STACKFIX_LD_VAR := LD_PRELOAD
endif
STACKFIX := $(TUTORIAL)/dpi/stackfix.$(STACKFIX_EXT)

$(STACKFIX): $(STACKFIX_SRC)
	@echo Building stackfix interposer for $(OS) ...
	$(CC) $(STACKFIX_CFLAGS) -o $@ $< $(STACKFIX_LIBS)

.PHONY: b_sim
SIM_WORK_DIR ?= .
b_sim: $(STACKFIX)
	@echo Bluesim simulation ...
	cd "$(SIM_WORK_DIR)" && $(STACKFIX_LD_VAR)="$(abspath $(STACKFIX))" LD_LIBRARY_PATH="$(abspath $(BIN_DIR))" "$(abspath $(B_SIM_EXE))" $(SIM_ARGS)
	@echo Bluesim simulation finished

.PHONY: b_sim_vcd
b_sim_vcd: $(STACKFIX)
	@echo Bluesim simulation and dumping VCD in $(BUILD_DIR)/dump.vcd ...
	$(STACKFIX_LD_VAR)=$(STACKFIX) LD_LIBRARY_PATH=. $(B_SIM_EXE) -V
	@echo Bluesim simulation and dumping VCD in $(BUILD_DIR)/dump.vcd finished

# ================================================================
# CONVENIENCE TARGETS
# ================================================================

# Quick compile and run
.PHONY: run
run: dev

# Ultra-quick test iteration
.PHONY: test
test: lightning

# Build and run immediately  
.PHONY: go
go: lightning
	@echo "Running simulation..."
	LD_LIBRARY_PATH=. $(B_SIM_EXE)

# Time the build to measure improvements
.PHONY: time-build
time-build:
	@echo "Timing build..."
	time $(MAKE) clean lightning

# ================================================================
# Verilog
# ================================================================
V_DIRS = -vdir "$(V_RTL_DIR)" -bdir "$(V_BUILD_DIR)" -info-dir "$(V_BUILD_DIR)"
V_SIM_EXE = $(BIN_DIR)/$(TOPMODULE)_v_sim

# Verilog sim also needs the BDPI/DPI C objects linked (e.g. for `import "BDPI" ...`),
# otherwise the external simulator link step fails with undefined symbols.
V_DPI_OBJS := $(patsubst %.c,$(V_BUILD_DIR)/%.o,$(BDPI_SRCS))
V_DPI_CFLAGS ?= -O1 -std=c11 -I$(BLUESPECDIR)/Include -Idpi

ifeq ($(BDPI),1)
$(V_BUILD_DIR)/%.o : %.c
	@mkdir -p $(dir $@)
	$(CC) -c $(V_DPI_CFLAGS) $< -o $@
endif

# When using Verilator as the Verilog simulator, `bsc -verilog -e` drives Verilator,
# and the right way to inject extra objects is via Verilator's `-LDFLAGS` option.
# (`-Xl` is for the C/C++ linker used by Bluesim/SystemC flows and is not forwarded.)
V_VERILATOR_LDFLAGS := -Xv -LDFLAGS -Xv "$(abspath $(V_DPI_OBJS))"

# Keep Verilator build artifacts under $(V_BUILD_DIR) as well (avoid top-level obj_dir_*).
V_VERILATOR_ARGS :=
ifeq ($(V_SIM),verilator)
V_VERILATOR_ARGS += -Xv --Mdir -Xv "$(abspath $(V_BUILD_DIR))/obj_dir"
endif

.PHONY: v_all
v_all: v_compile v_link v_sim

.PHONY: v_compile
v_compile:
	mkdir -p "$(V_BUILD_DIR)" "$(V_RTL_DIR)" "$(BIN_DIR)"
	@echo Compiling for Verilog ...
	bsc -u -verilog $(V_DIRS) $(BSC_VERILOG_FLAGS) -use-dpi $(BSC_PATHS) -g $(TOPMODULE) "$(TOPFILE)"
	@echo Compiling for Verilog finished

.PHONY: v_link
v_link: $(V_DPI_OBJS)
	@echo Linking for Verilog sim ...
	bsc -e $(TOPMODULE) -verilog -use-dpi -o "$(V_SIM_EXE)" $(V_DIRS) -vsim $(V_SIM) $(V_VERILATOR_ARGS) $(V_VERILATOR_LDFLAGS) "$(V_RTL_DIR)/$(TOPMODULE).v"
	@echo Linking for Verilog sim finished

.PHONY: v_sim
v_sim:
	@echo Verilog simulation...
	"$(V_SIM_EXE)"
	@echo Verilog simulation finished

.PHONY: v_sim_vcd
v_sim_vcd:
	@echo Verilog simulation and dumping VCD in dump.vcd ...
	$(V_SIM_EXE) +bscvcd
	@echo Verilog simulation and dumping VCD in dump.vcd finished

# ================================================================
# BDPI Support (static object compilation)
# ================================================================
ifeq ($(BDPI),1)
$(BDPI_OBJ): $(BDPI_C_SRC)
	@echo Compiling BDPI C source $(BDPI_C_SRC) to object $(BDPI_OBJ)...
	$(CC) -c $(BDPI_CFLAGS) -I$(dir $(BDPI_C_SRC)) $(BDPI_C_SRC) -o $(BDPI_OBJ)
	@echo BDPI object built: $(BDPI_OBJ)
endif

# ================================================================
# Cleanup
# ================================================================
.PHONY: clean
clean:
	rm -rf $(BUILD_ROOT) build_b_sim* build_v* verilog_RTL* *~ src/*~ $(BDPI_OBJ)

.PHONY: full_clean
full_clean:
	rm -rf $(BUILD_ROOT) build_b_sim* build_v* verilog_RTL* *~ src/*~ $(BDPI_OBJ)
	rm -f *.vcd

.PHONY: clean_current
clean_current:
	rm -rf $(B_SIM_BUILD_DIR) $(V_BUILD_DIR) verilog_RTL_$(TOPFILE_BASE)_$(TOPMODULE)
	rm -f $(B_SIM_EXE) $(V_SIM_EXE)

# ================================================================
# HELP
# ================================================================
.PHONY: help
help:
	@echo "Bluespec Build System"
	@echo "Build directory root: $(BUILD_ROOT)/"
	@echo "Bluesim build dir:    $(BUILD_ROOT)/bluesim/<source>_<module>/"
	@echo "Verilog build dir:    $(BUILD_ROOT)/verilog/<source>_<module>/"
	@echo "Executables:          $(BUILD_ROOT)/bin/"
	@echo ""
	@echo "Build Targets (fastest to slowest):"
	@echo ""
	@echo "DEVELOPMENT (use these):"
	@echo "  lightning    - Ultra-fast build (minimal features)"
	@echo "  dev          - Fast development build (DEFAULT)"
	@echo "  test         - Same as lightning"
	@echo "  go           - Lightning build + run simulation"
	@echo "  run          - Same as dev"
	@echo ""
	@echo "DEBUGGING:"
	@echo "  debug        - Full debugging build (slow, all features)"
	@echo ""  
	@echo "ORIGINAL TARGETS:"
	@echo "  b_all        - Full Bluesim build (uses current mode)"
	@echo "  v_all        - Full Verilog build"
	@echo "  b_sim        - Just run simulation"
	@echo "  b_sim_vcd    - Run simulation with VCD dump"
	@echo ""
	@echo "UTILITIES:"
	@echo "  time-build     - Time the build to measure performance"
	@echo "  clean          - Clean all build files"
	@echo "  clean_current  - Clean only current module's build files"
	@echo "  full_clean     - Clean everything"
	@echo "  help           - Show this help"
	@echo ""
	@echo "EXAMPLES:"
	@echo "  make              # Fast development build"
	@echo "  make go           # Ultra-fast build and run"
	@echo "  make debug        # When you need full debugging"
	@echo "  make time-build   # Measure build performance"
