###  -*-Makefile-*-
# Copyright (c) 2018-2020 Bluespec, Inc. All Rights Reserved

# ================================================================

# ================================================================

include ./res/Include_Makefile.mk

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

.PHONY: test_bsv_pmu_all
test_bsv_pmu_all: test_bsv_pmu test_bsv_pmu_multiset

.PHONY: test_pmu0_retile_repro
test_pmu0_retile_repro:
	$(MAKE) TOPFILE=test/SMU/PMU0RetileReproTest.bsv TOPMODULE=mkPMU0RetileReproTest b_all

.PHONY: test_pmu_retile_b2l
test_pmu_retile_b2l:
	$(MAKE) TOPFILE=test/SMU/PMURetileB2LSingleMatrixTest.bsv TOPMODULE=mkPMURetileB2LSingleMatrixTest b_all

.PHONY: test_pmu_retile_b2l_multi
test_pmu_retile_b2l_multi:
	$(MAKE) TOPFILE=test/SMU/PMURetileB2LMultiMatrixTest.bsv TOPMODULE=mkPMURetileB2LMultiMatrixTest b_all

.PHONY: test_switchbox
test_switchbox:
	$(MAKE) TOPFILE=test/Interconnect/SwitchBoxTest.bsv TOPMODULE=mkSwitchBoxTest b_all

.PHONY: test_switchbox_full
test_switchbox_full:
	$(MAKE) TOPFILE=test/Interconnect/SwitchBoxFullTest.bsv TOPMODULE=mkSwitchBoxFullTest b_all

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

.PHONY: test_pmu_accum_singleton
test_pmu_accum_singleton:
	$(MAKE) TOPFILE=test/PMUAccumSingletonTest.bsv TOPMODULE=mkPMUAccumSingletonTest b_all

.PHONY: test_evict
test_evict:
	$(MAKE) TOPFILE=test/EvictTest.bsv TOPMODULE=mkEvictTest b_all

# ================================================================
# Parallel Read Tests
# ================================================================
.PHONY: test_parallel_l2b
test_parallel_l2b:
	$(MAKE) TOPFILE=test/PMUParallelL2BTest.bsv TOPMODULE=mkPMUParallelL2BTest b_all

.PHONY: test_parallel_b2l
test_parallel_b2l:
	$(MAKE) TOPFILE=test/PMUParallelB2LTest.bsv TOPMODULE=mkPMUParallelB2LTest b_all

.PHONY: test_parallel_repeat
test_parallel_repeat:
	$(MAKE) TOPFILE=test/PMUParallelRepeatTest.bsv TOPMODULE=mkPMUParallelRepeatTest b_all

.PHONY: test_parallel_multiblock
test_parallel_multiblock:
	$(MAKE) TOPFILE=test/PMUParallelMultiBlockTest.bsv TOPMODULE=mkPMUParallelMultiBlockTest b_all

.PHONY: test_parallel_b2l_multiblock
test_parallel_b2l_multiblock:
	$(MAKE) TOPFILE=test/PMUParallelB2LMultiBlockTest.bsv TOPMODULE=mkPMUParallelB2LMultiBlockTest b_all

.PHONY: test_parallel_heads16 test_parallel_heads32 test_parallel_heads_all
test_parallel_heads16:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_16x16_16heads b_all
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParB2L_16x16_n16 b_all

test_parallel_heads32:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_32x32_32heads b_all
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParB2L_32x32_n32 b_all

test_parallel_heads_all: test_parallel_heads16 test_parallel_heads32

.PHONY: test_parallel_l2b_8x8
test_parallel_l2b_8x8:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_8x8_n4m4 b_all

.PHONY: test_parallel_l2b_nonsquare
test_parallel_l2b_nonsquare:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_16x8_n4m2 b_all

.PHONY: test_parallel_l2b_n1m1
test_parallel_l2b_n1m1:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_n1m1 b_all

.PHONY: test_parallel_l2b_single_row
test_parallel_l2b_single_row:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_1x8_n2m1 b_all

.PHONY: test_parallel_l2b_single_col
test_parallel_l2b_single_col:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParL2B_8x1_n1m2 b_all

.PHONY: test_parallel_promotes
test_parallel_promotes:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParRepeatPromotes b_all

.PHONY: test_parallel_repeat_promote_rank3
test_parallel_repeat_promote_rank3:
	$(MAKE) TOPFILE=test/PMUParallelRepeatPromoteTest.bsv TOPMODULE=mkPMUParallelRepeatPromoteTest b_all

.PHONY: test_parallel_repeat_promote_rank4
test_parallel_repeat_promote_rank4:
	$(MAKE) TOPFILE=test/PMUParallelRepeatPromoteRank4Test.bsv TOPMODULE=mkPMUParallelRepeatPromoteRank4Test b_all

.PHONY: test_parallel_b2l_8x8
test_parallel_b2l_8x8:
	$(MAKE) TOPFILE=test/PMUParallelTestSuite.bsv TOPMODULE=mkPMUParB2L_8x8_n2m2 b_all

.PHONY: test_accum_b2l
test_accum_b2l:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2LTest b_all

.PHONY: test_accum_b2l_repeat
test_accum_b2l_repeat:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2LRepeatTest b_all

.PHONY: test_accum_b2l_m3
test_accum_b2l_m3:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_m3Test b_all

.PHONY: test_accum_b2l_n4
test_accum_b2l_n4:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_n4Test b_all

.PHONY: test_accum_b2l_outer
test_accum_b2l_outer:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_outerTest b_all

.PHONY: test_accum_b2l_throttled
test_accum_b2l_throttled:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_throttledTest b_all

.PHONY: test_accum_b2l_subblk
test_accum_b2l_subblk:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_subblkThrottledTest b_all

.PHONY: test_accum_b2l_twostage
test_accum_b2l_twostage:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUAccumB2L_twoStageTest b_all

.PHONY: test_c12_replay
test_c12_replay:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUC12ReplayTest b_all

.PHONY: test_depar_join
test_depar_join:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkPMUDeparJoinTest b_all

.PHONY: test_accum_np_ar2
test_accum_np_ar2:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkAccumNP_d3452_ar2 b_all

.PHONY: test_accum_np_ar3
test_accum_np_ar3:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkAccumNP_d3452_ar3 b_all

.PHONY: test_accum_np_ar4
test_accum_np_ar4:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkAccumNP_d3452_ar4 b_all

.PHONY: test_accum_np_ar3_nored
test_accum_np_ar3_nored:
	$(MAKE) TOPFILE=test/PMUAccumB2LTest.bsv TOPMODULE=mkAccumNP_d3452_ar3_nored b_all

.PHONY: test_accum_np_all
test_accum_np_all: test_accum_np_ar2 test_accum_np_ar3 test_accum_np_ar4 test_accum_np_ar3_nored

.PHONY: test_parallel_all
test_parallel_all: test_parallel_l2b test_parallel_b2l test_parallel_repeat \
	test_parallel_l2b_8x8 test_parallel_l2b_nonsquare test_parallel_l2b_n1m1 \
	test_parallel_l2b_single_row test_parallel_l2b_single_col \
	test_parallel_promotes test_parallel_repeat_promote_rank3 \
	test_parallel_repeat_promote_rank4 \
	test_parallel_multiblock test_parallel_b2l_multiblock test_parallel_b2l_8x8 \
	test_accum_b2l test_accum_b2l_repeat test_accum_b2l_m3 test_accum_b2l_n4 \
	test_accum_b2l_outer test_accum_b2l_throttled test_accum_b2l_subblk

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

.PHONY: vgen
vgen:
	$(MAKE) TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest v_compile