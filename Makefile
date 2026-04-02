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

.PHONY: test_pmu_token_loop
test_pmu_token_loop:
	$(MAKE) TOPFILE=test/PMUTokenLoopTest.bsv TOPMODULE=mkPMUTokenLoopTest b_all

.PHONY: test_pmu_pause_all
test_pmu_pause_all: test_pmu_pause_store test_pmu_pause_load

# ================================================================
# BSV PMU Tests (pure BSV, no C BDPI)
# ================================================================
.PHONY: test_bsv_pmu
test_bsv_pmu:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest.bsv TOPMODULE=mkBSVPMUTest b_all

.PHONY: test_bsv_pmu_multiset
test_bsv_pmu_multiset:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest.bsv TOPMODULE=mkBSVPMUMultiSetTest b_all

.PHONY: test_bsv_pmu_preemption
test_bsv_pmu_preemption:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest.bsv TOPMODULE=mkBSVPMUPreemptionTest b_all

.PHONY: test_bsv_pmu_all
test_bsv_pmu_all: test_bsv_pmu test_bsv_pmu_multiset test_bsv_pmu_preemption

# ================================================================
# BSV PMU Level 2 Tests (dealloc, non-dealloc, preemption readback)
# ================================================================
.PHONY: test_bsv_pmu_l2_dealloc
test_bsv_pmu_l2_dealloc:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level2.bsv TOPMODULE=mkBSVPMUL2DeallocTest b_all

.PHONY: test_bsv_pmu_l2_nodealloc
test_bsv_pmu_l2_nodealloc:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level2.bsv TOPMODULE=mkBSVPMUL2NonDeallocReadTest b_all

.PHONY: test_bsv_pmu_l2_preempt_readback
test_bsv_pmu_l2_preempt_readback:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level2.bsv TOPMODULE=mkBSVPMUL2PreemptReadbackTest b_all

.PHONY: test_bsv_pmu_l2_preempt_load
test_bsv_pmu_l2_preempt_load:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level2.bsv TOPMODULE=mkBSVPMUL2PreemptDuringLoadTest b_all

.PHONY: test_bsv_pmu_l2_all
test_bsv_pmu_l2_all: test_bsv_pmu_l2_dealloc test_bsv_pmu_l2_nodealloc test_bsv_pmu_l2_preempt_readback test_bsv_pmu_l2_preempt_load

# ================================================================
# BSV PMU Level 3 Tests (neighbor logic on 2x2 grid)
# ================================================================
.PHONY: test_bsv_pmu_l3_store_load
test_bsv_pmu_l3_store_load:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3NeighborStoreLoadTest b_all

.PHONY: test_bsv_pmu_l3_dealloc
test_bsv_pmu_l3_dealloc:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3NeighborDeallocTest b_all

.PHONY: test_bsv_pmu_l3_full_spill
test_bsv_pmu_l3_full_spill:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3FullSpillTest b_all

.PHONY: test_bsv_pmu_l3_preempt_store
test_bsv_pmu_l3_preempt_store:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3PreemptNeighborStoreTest b_all

.PHONY: test_bsv_pmu_l3_preempt_load
test_bsv_pmu_l3_preempt_load:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3PreemptNeighborLoadTest b_all

.PHONY: test_bsv_pmu_l3_cross_pmu
test_bsv_pmu_l3_cross_pmu:
	$(MAKE) TOPFILE=test/SMU/BSVPMUTest_level3.bsv TOPMODULE=mkBSVPMUL3CrossPMUTest b_all

.PHONY: test_bsv_pmu_l3_all
test_bsv_pmu_l3_all: test_bsv_pmu_l3_store_load test_bsv_pmu_l3_dealloc test_bsv_pmu_l3_preempt_store test_bsv_pmu_l3_preempt_load test_bsv_pmu_l3_full_spill test_bsv_pmu_l3_cross_pmu

.PHONY: test_evict
test_evict:
	$(MAKE) TOPFILE=test/EvictTest.bsv TOPMODULE=mkEvictTest b_all

# ================================================================
# Synthesis wrapper: compile ReconfigurableMemoryUnit for area estimation
# ================================================================
.PHONY: synth_pmu
synth_pmu:
	$(MAKE) TOPFILE=test/SynthMemoryUnit.bsv TOPMODULE=mkSynthMemoryUnit BDPI=0 b_compile

.PHONY: synth_pmu_verilog
synth_pmu_verilog:
	$(MAKE) TOPFILE=test/SynthMemoryUnit.bsv TOPMODULE=mkSynthMemoryUnit BDPI=0 v_compile

# ================================================================
# Static PMU (no neighbor logic): compile for area estimation
# ================================================================
.PHONY: synth_static_pmu
synth_static_pmu:
	$(MAKE) TOPFILE=test/SynthStaticPMU.bsv TOPMODULE=mkSynthStaticPMU BDPI=0 b_compile

.PHONY: synth_static_pmu_verilog
synth_static_pmu_verilog:
	$(MAKE) TOPFILE=test/SynthStaticPMU.bsv TOPMODULE=mkSynthStaticPMU BDPI=0 v_compile