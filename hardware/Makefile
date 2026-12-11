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

# ================================================================
# Cache subsystem — isolated targets
#
# All tops below are keyed on their own (TOPFILE, TOPMODULE), and
# B_SIM_BUILD_DIR is per-key (res/Include_Makefile.mk), so -bdir/.bo
# artifacts are NOT shared with the full-system build. Only build/bin
# is shared, and the exe name is $(TOPMODULE)_b_sim, so these are safe
# to build alongside another top (CPU contention aside: each b_compile
# self-parallelizes to -j$(NPROC)).
# ================================================================

# Elaboration-only checks. Both tops are Empty/structural with nothing to
# drive, so compiling IS the whole test: it is what surfaces rule conflicts
# and scheduling errors. There is no b_sim to run.
#
# These use b_compile_mono, not b_compile, and must. L2Cache.bsv and
# OffChipMemory.bsv import Semi_FIFOF and AXI4_Types from bsc-contrib's
# AMBA_Fabrics. b_compile builds each .bsv separately with BSC_SINGLE, which
# has no `-u`, so a per-file compile cannot chase an import it has no .bo for
# and dies with S0003 "Cannot find the binary file `Semi_FIFOF.bo'". It is a
# missing-.bo error, NOT a bug in the cache. b_compile_mono uses one bsc
# invocation with `-u`, which compiles the contrib packages on demand.
# (gen_bsv_deps.py only scans src and test, so contrib is invisible to it.)
.PHONY: cache_elab_pmu
cache_elab_pmu:
	$(MAKE) TOPFILE=src/SMU/CachePMUElabCheck.bsv TOPMODULE=mkCachePMUElabCheck b_compile_mono

.PHONY: cache_elab_l2
cache_elab_l2:
	$(MAKE) TOPFILE=src/Cache/CacheImports.bsv TOPMODULE=mkL2Subsystem b_compile_mono

.PHONY: cache_elab_all
cache_elab_all: cache_elab_pmu cache_elab_l2

# KvCacheRead / KvCacheWrite IOUnit sub-unit tests. NOTE: these exercise
# src/SCU/elements/ReconfigurableIOUnit.bsv (the Tag_KVRead/Tag_KVWrite
# nodes), not src/Cache/. They are the only existing coverage of the KV
# path, and Tag_KVRead is live in the FA graphs.
.PHONY: test_kvcache_read_ragged
test_kvcache_read_ragged:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheReadRaggedBurstTest b_all

.PHONY: test_kvcache_read_multitile
test_kvcache_read_multitile:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheReadMultiTileBurstTest b_all

.PHONY: test_kvcache_read_stopbump
test_kvcache_read_stopbump:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheReadRaggedStopBumpTest b_all

.PHONY: test_kvcache_write_repeat
test_kvcache_write_repeat:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheWriteRepeatCountTest b_all

.PHONY: test_kvcache_write_late_endtoken
test_kvcache_write_late_endtoken:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheWriteLateRequestEndTokenTest b_all

.PHONY: test_kvcache_read_credit
test_kvcache_read_credit:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheReadCreditGatingTest b_all

.PHONY: test_kvcache_write_credit
test_kvcache_write_credit:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheReadWriteTest.bsv TOPMODULE=mkKvCacheWriteCreditGatingTest b_all

.PHONY: test_kvcache_all
test_kvcache_all: test_kvcache_read_ragged test_kvcache_read_multitile \
                  test_kvcache_read_stopbump test_kvcache_write_repeat \
                  test_kvcache_write_late_endtoken \
                  test_kvcache_read_credit test_kvcache_write_credit

# L1 dealloc-bit read dispositions (RETAIN vs DEALLOC). test/Cache/L1DeallocTest.bsv
# imports only L1Cache + CacheTypes -- no CacheImports -- so it needs no
# bsc-contrib packages and builds on the normal parallel b_all path.
.PHONY: test_l1_retain
test_l1_retain:
	$(MAKE) TOPFILE=test/Cache/L1DeallocTest.bsv TOPMODULE=mkL1RetainWritesBackTest b_all

.PHONY: test_l1_dealloc
test_l1_dealloc:
	$(MAKE) TOPFILE=test/Cache/L1DeallocTest.bsv TOPMODULE=mkL1DeallocSkipsWritebackTest b_all

.PHONY: test_l1_dealloc_all
test_l1_dealloc_all: test_l1_retain test_l1_dealloc

# Everything on the cache track: two elaboration checks, the 7 KV IOUnit
# sub-unit tests, and the two L1 dealloc-disposition tests. 11 tops, all green
# as of 2026-08-25.
.PHONY: test_cache_all
test_cache_all: cache_elab_all test_kvcache_all test_l1_dealloc_all

# KvCacheRead multi-physical tile fold, as a differential test: the same four
# out_shape/stride pairs the small (drains) and big (deadlocks) FA graphs
# actually use. See the header of test/SCU/elements/KvCacheFoldedReadTest.bsv.
.PHONY: test_kvread_unfolded_a
test_kvread_unfolded_a:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadUnfoldedATest b_all

.PHONY: test_kvread_unfolded_b
test_kvread_unfolded_b:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadUnfoldedBTest b_all

.PHONY: test_kvread_folded_a
test_kvread_folded_a:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadFoldedATest b_all

.PHONY: test_kvread_folded_b
test_kvread_folded_b:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadFoldedBTest b_all

.PHONY: test_kvread_fold_all
test_kvread_fold_all: test_kvread_unfolded_a test_kvread_unfolded_b \
                      test_kvread_folded_a test_kvread_folded_b

# Same fold shapes under a backpressuring consumer (1-in-7), matching the
# CONS_STALL ~72% the real KVRead nodes measure.
.PHONY: test_kvread_fold_throttled
test_kvread_fold_throttled:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadUnfoldedAThrottledTest b_all
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadFoldedAThrottledTest b_all
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadFoldedBThrottledTest b_all

.PHONY: test_kvread_nontile
test_kvread_nontile:
	$(MAKE) TOPFILE=test/SCU/elements/KvCacheFoldedReadTest.bsv TOPMODULE=mkKvReadNonTilePayloadIgnoredTest b_all
