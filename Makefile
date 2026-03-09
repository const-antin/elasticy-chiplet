###  -*-Makefile-*-
# Copyright (c) 2018-2020 Bluespec, Inc. All Rights Reserved

# ================================================================

# Optional: override default BDPI C source
# BDPI_C_SRC ?= # dpi/getput.cpp dpi/matmul_tile.c dpi/pmu.cpp

# Add SMU directory to search path
BSC_PATH1 = src/SMU:src/Interconnect:src/OffChip:src/SCU:src/SCU/Packs:src/SCU/Elements:

# ================================================================
# Ramulator flags for linking


include ./res/Include_Makefile.mk

.PHONY: auto_tests

auto_tests:
	./run_tests.sh

# ================================================================
# PMU Pause/Resume Tests
# ================================================================
.PHONY: test_pmu_pause_store
test_pmu_pause_store:
	$(MAKE) TOPFILE=test/PMUPauseStoreTest.bsv TOPMODULE=mkPMUPauseStoreTest b_all

.PHONY: test_pmu_pause_load
test_pmu_pause_load:
	$(MAKE) TOPFILE=test/PMUPauseLoadTest.bsv TOPMODULE=mkPMUPauseLoadTest b_all

.PHONY: test_pmu_cross_pmu
test_pmu_cross_pmu:
	$(MAKE) TOPFILE=test/PMUCrossPMUTest.bsv TOPMODULE=mkPMUCrossPMUTest b_all

.PHONY: test_pmu_token_loop
test_pmu_token_loop:
	$(MAKE) TOPFILE=test/PMUTokenLoopTest.bsv TOPMODULE=mkPMUTokenLoopTest b_all

.PHONY: test_pmu_pause_all
test_pmu_pause_all: test_pmu_pause_store test_pmu_pause_load test_pmu_cross_pmu