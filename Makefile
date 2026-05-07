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

.PHONY: test_pmu_token_loop
test_pmu_token_loop:
	$(MAKE) TOPFILE=test/PMUTokenLoopTest.bsv TOPMODULE=mkPMUTokenLoopTest b_all

.PHONY: test_pmu_self_loop
test_pmu_self_loop:
	$(MAKE) TOPFILE=test/PMUSelfLoopThroughputTest.bsv TOPMODULE=mkPMUSelfLoopThroughputTest b_all

.PHONY: test_pmu_multi_stream
test_pmu_multi_stream:
	$(MAKE) TOPFILE=test/PMUMultiStreamGapTest.bsv TOPMODULE=mkPMUMultiStreamGapTest b_all

.PHONY: test_pmu_backpressure
test_pmu_backpressure:
	$(MAKE) TOPFILE=test/PMUBackpressureGapTest.bsv TOPMODULE=mkPMUBackpressureGapTest b_all

.PHONY: test_pmu_chain_st
test_pmu_chain_st:
	$(MAKE) TOPFILE=test/PMUChainStopTokenTest.bsv TOPMODULE=mkPMUChainStopTokenTest b_all

.PHONY: test_gemm_pmu_isolation
test_gemm_pmu_isolation:
	$(MAKE) TOPFILE=test/GemmPMUIsolationTest.bsv TOPMODULE=mkGemmPMUIsolationTest b_all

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

.PHONY: test_switchbox
test_switchbox:
	$(MAKE) TOPFILE=test/Interconnect/SwitchBoxTest.bsv TOPMODULE=mkSwitchBoxTest b_all

.PHONY: test_ic_throughput
test_ic_throughput:
	$(MAKE) TOPFILE=test/Interconnect/VCInterconnectThroughputTest.bsv TOPMODULE=mkVCInterconnectThroughputTest b_all

.PHONY: test_io_ic_throughput
test_io_ic_throughput:
	$(MAKE) TOPFILE=test/Interconnect/IOtoICThroughputTest.bsv TOPMODULE=mkIOtoICThroughputTest b_all

.PHONY: test_io_ic_pmu_throughput
test_io_ic_pmu_throughput:
	$(MAKE) TOPFILE=test/Interconnect/IOtoICThroughputTest.bsv TOPMODULE=mkIOtoICToPMUThroughputTest b_all

.PHONY: test_pmu_accum
test_pmu_accum:
	$(MAKE) TOPFILE=test/PMUAccumTest.bsv TOPMODULE=mkPMUAccumTest b_all

.PHONY: test_evict
test_evict:
	$(MAKE) TOPFILE=test/EvictTest.bsv TOPMODULE=mkEvictTest b_all

# 2 IO (SelectGen) + 2 PMU on shared mkOffChipCreditMultiArbiter; tune ModernHeteroSystemImports.bsv to see throttling.
.PHONY: test_offchip_flood
test_offchip_flood:
	$(MAKE) TOPFILE=test/System/OffChipCreditFloodTest.bsv TOPMODULE=mkOffChipCreditFloodTest b_all

# ================================================================
# GemmNode / Systolic Array Throughput Tests
# ================================================================
.PHONY: test_gemmnode
test_gemmnode:
	$(MAKE) TOPFILE=test/SCU/Operators/TestGemmNode.bsv TOPMODULE=mkGemmNodeTest b_all

.PHONY: test_systolic_2x2
test_systolic_2x2:
	$(MAKE) TOPFILE=test/SCU/Operators/TestSystolicArray.bsv TOPMODULE=mkSystolicArrayTest b_all

.PHONY: test_systolic_4x4
test_systolic_4x4:
	$(MAKE) TOPFILE=test/SCU/Operators/TestSystolicArray4x4.bsv TOPMODULE=mkSystolicArray4x4Test b_all

.PHONY: test_systolic_4x4_pipeline
test_systolic_4x4_pipeline:
	$(MAKE) TOPFILE=test/SCU/Operators/TestSystolicArray4x4Pipeline.bsv TOPMODULE=mkSystolicArray4x4PipelineTest b_all

.PHONY: test_ic_contention
test_ic_contention:
	$(MAKE) TOPFILE=test/Interconnect/ICContentionTest.bsv TOPMODULE=mkICContentionTest b_all