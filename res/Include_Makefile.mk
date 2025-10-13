# ================================================================
# BSV/Verilog build environment - Generic build infrastructure
# ================================================================
TUTORIAL ?= .
RESOURCES_DIR ?= $(TUTORIAL)/res
TOPLANG ?= BSV

# ================================================================
# Determine source extension
ifeq ($(TOPLANG),BSV)
SRC_EXT=bsv
else ifeq ($(TOPLANG),BH)
SRC_EXT=bs
else
SRC_EXT=TOPLANG_NOT_DEFINED
endif

CC ?= clang

TOPFILE ?= src/Top.$(SRC_EXT)
TOPMODULE ?= mkTop
NPROC := $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)

# ================================================================
# Safe build directories (per TOPFILE/TOPMODULE)
TOPDIR_SAFE = $(subst /,_,$(TOPFILE)_$(TOPMODULE))

BUILD_DIR = build
B_SIM_BUILD_DIR = $(BUILD_DIR)/bluesim_$(TOPDIR_SAFE)
V_BUILD_DIR     = $(BUILD_DIR)/verilog_$(TOPDIR_SAFE)
BIN_DIR         = $(BUILD_DIR)/bin_$(TOPDIR_SAFE)
OBJ_DIR         = $(BUILD_DIR)/obj_$(TOPDIR_SAFE)

# ================================================================
# Compiler flags
BSC_COMP_FLAGS += -keep-fires -aggressive-conditions -no-warn-action-shadowing -check-assert -cpp \
	+RTS -K3G -RTS -show-range-conflict -show-schedule -Xc "lm" -steps-max-intervals 10000000 -v -show-stats -sched-dot
BSC_LINK_FLAGS += -keep-fires -Xc "lm" -show-stats +RTS -K3G -RTS
BSC_PATHS = -p $(BSC_PATH1)src:$(RESOURCES_DIR):+
V_SIM ?= verilator

# ================================================================
# BDPI Support (static object compilation)
BDPI_OBJ = $(patsubst dpi/%.c,$(OBJ_DIR)/%.o,$(filter %.c,$(BDPI_C_SRC))) \
           $(patsubst dpi/%.cpp,$(OBJ_DIR)/%.o,$(filter %.cpp,$(BDPI_C_SRC)))

ifeq ($(BDPI_C_SRC),)
# No BDPI C source specified
else
$(OBJ_DIR)/%.o: dpi/%.c
	@echo Compiling $< to $@...
	mkdir -p $(OBJ_DIR)
	gcc -fPIC -c $< -o $@
	@echo Built: $@

$(OBJ_DIR)/%.o: dpi/%.cpp
	@echo Compiling $< to $@...
	mkdir -p $(OBJ_DIR)
	cd ramulator2/src && g++ -fPIC -c ../../$< -I. -I../ext/spdlog/include -I../ext/yaml-cpp/include -std=c++17 -o ../../$@
	@echo Built: $@
endif

# ================================================================
# Bluesim
B_SIM_DIRS = -simdir $(B_SIM_BUILD_DIR) -bdir $(B_SIM_BUILD_DIR) -info-dir $(B_SIM_BUILD_DIR)
B_SIM_EXE = $(BIN_DIR)/$(TOPMODULE)_b_sim

.PHONY: b_all
b_all: b_compile b_link b_sim

.PHONY: b_compile
b_compile:
	mkdir -p $(B_SIM_BUILD_DIR) $(BIN_DIR)
	@echo Compiling for Bluesim ...
	bsc -u -sim $(B_SIM_DIRS) $(BSC_COMP_FLAGS) $(BSC_DEFS) $(BSC_PATHS) -g $(TOPMODULE) $(TOPFILE)
	@echo Compiling for Bluesim finished

BSC_LD_OBJS := $(foreach o,$(BDPI_OBJS),-Xl $(o))

.PHONY: b_link
b_link: $(BDPI_OBJS)
	@echo Linking for Bluesim ...
	bsc -e $(TOPMODULE) -sim \
		-o $(B_SIM_EXE) \
		$(B_SIM_DIRS) \
		$(BSC_LINK_FLAGS) \
		$(BSC_PATHS) \
		$(BDPI_OBJ)
	@echo Linking for Bluesim finished

.PHONY: b_sim
b_sim:
	@echo Bluesim simulation ...
	LD_LIBRARY_PATH=. $(B_SIM_EXE)
	@echo Bluesim simulation finished

.PHONY: b_sim_vcd
b_sim_vcd:
	@echo Bluesim simulation and dumping VCD in $(BUILD_DIR)/dump.vcd ...
	LD_LIBRARY_PATH=. $(B_SIM_EXE) -V
	@echo Bluesim simulation and dumping VCD in $(BUILD_DIR)/dump.vcd finished

# ================================================================
# Verilog
V_DIRS = -vdir $(V_BUILD_DIR)/rtl -bdir $(V_BUILD_DIR) -info-dir $(V_BUILD_DIR)
V_SIM_EXE = $(BIN_DIR)/$(TOPMODULE)_v_sim

.PHONY: v_all
v_all: v_compile v_link v_sim

.PHONY: v_compile
v_compile:
	mkdir -p $(V_BUILD_DIR) $(V_BUILD_DIR)/rtl $(BIN_DIR)
	@echo Compiling for Verilog ...
	bsc -u -verilog $(V_DIRS) $(BSC_COMP_FLAGS) -use-dpi $(BSC_PATHS) -g $(TOPMODULE) $(TOPFILE)
	@echo Compiling for Verilog finished

.PHONY: v_link
v_link:
	@echo Linking for Verilog sim ...
	bsc -e $(TOPMODULE) -verilog -use-dpi -o $(V_SIM_EXE) $(V_DIRS) -vsim $(V_SIM) $(V_BUILD_DIR)/rtl/$(TOPMODULE).v
	@echo Linking for Verilog sim finished

.PHONY: v_sim
v_sim:
	@echo Verilog simulation...
	$(V_SIM_EXE)
	@echo Verilog simulation finished

.PHONY: v_sim_vcd
v_sim_vcd:
	@echo Verilog simulation and dumping VCD in $(BUILD_DIR)/dump.vcd ...
	$(V_SIM_EXE) +bscvcd
	@echo Verilog simulation and dumping VCD in $(BUILD_DIR)/dump.vcd finished

# ================================================================
# Cleanup
.PHONY: clean
clean:
	rm -rf $(B_SIM_BUILD_DIR)/* $(V_BUILD_DIR)/* $(OBJ_DIR)/* *~ src/*~ $(BDPI_OBJ)

.PHONY: full_clean
full_clean:
	rm -rf $(BUILD_DIR) *~ src/*~
	rm -f *.vcd

.PHONY: clean_build
clean_build:
	rm -rf $(BUILD_DIR)

.PHONY: clean_bin
clean_bin:
	rm -rf $(BIN_DIR)

.PHONY: clean_obj
clean_obj:
	rm -rf $(OBJ_DIR)
