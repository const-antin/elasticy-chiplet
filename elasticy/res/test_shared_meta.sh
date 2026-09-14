#!/usr/bin/env bash
# Compile/link/run actual shared-core and CU regressions. Bluesim can return 0
# after $finish(1), so require a PASS marker and reject explicit failures too.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 res/check_shared_meta_storage.py
mkdir -p build/shared-meta-checks
while read -r file top; do
    log="build/shared-meta-checks/$top.log"
    echo "Checking $top"
    if ! make "TOPFILE=$file" "TOPMODULE=$top" b_compile_mono b_link b_sim >"$log" 2>&1; then
        tail -60 "$log"
        exit 1
    fi
    if rg -i '\bFAIL(ED|URE)?\b|TEST FAILED|Error:' "$log" || ! rg -q 'PASS|TEST SUCCESS' "$log"; then
        tail -60 "$log"
        exit 1
    fi
    rg 'PASS|bits=' "$log"
done <<'TESTS'
test/SCU/Operators/MetaInstructionValidationTest.bsv mkMetaInstructionValidationTest
test/SCU/Operators/UnifiedMetaReshapeTest.bsv mkUnifiedMetaReshapeTest
test/SCU/Operators/UnifiedMetaReshapeTest.bsv mkUnifiedMetaGridReshapeTest
test/SCU/MetaComplexControlTest.bsv mkMetaComplexControlTest
test/SCU/Operators/UnifiedMetaTest.bsv mkUnifiedMetaTest
test/SCU/Operators/UnifiedMetaPartitionTest.bsv mkUnifiedMetaPartitionTest
test/SCU/Operators/UnifiedMetaIsolationTest.bsv mkUnifiedMetaIsolationTest
test/SCU/Operators/UnifiedMetaSourceTest.bsv mkUnifiedMetaCounterSourceTest
test/SCU/Operators/UnifiedMetaSourceTest.bsv mkUnifiedMetaDynamicCounterSourceTest
test/SCU/Operators/UnifiedMetaSourceTest.bsv mkUnifiedMetaRepeatSourceTest
test/SCU/Operators/UnifiedMetaReferenceTest.bsv mkUnifiedMetaReferenceTest
test/SCU/Operators/UnifiedMetaRoutingTest.bsv mkUnifiedMetaRoutingTest
test/SCU/Operators/UnifiedMetaComplexTest.bsv mkUnifiedMetaGatherTest
test/SCU/Operators/UnifiedMetaComplexTest.bsv mkUnifiedMetaMergeTest
test/SCU/Operators/UnifiedMetaComplexTest.bsv mkUnifiedMetaContextsTest
test/SCU/Operators/UnifiedMetaComplexTest.bsv mkUnifiedMetaContextsII1Test
test/SCU/Operators/UnifiedMetaComplexTest.bsv mkUnifiedMetaContextsDiscardStallTest
test/SCU/Operators/ParallelizeDirectTest.bsv mkParallelizeDirectTest
test/SCU/Operators/StepParallelizeDirectTest.bsv mkStepParallelizeDirectTest
test/SCU/elements/ScalarUnitRetileTest.bsv mkScalarUnitRetileTest
test/SCU/elements/ScalarUnitRetileTest.bsv mkScalarUnitRetileThroughputTest
test/SCU/elements/ScalarUnitAppendThroughputTest.bsv mkScalarUnitRowAppendThroughputTest
test/SCU/elements/ScalarUnitAppendThroughputTest.bsv mkScalarUnitColAppendThroughputTest
test/SCU/Operators/UnifiedMetaBoundaryTest.bsv mkUnifiedMetaBoundaryTest
test/SCU/Operators/UnifiedMetaPartitionBoundaryTest.bsv mkUnifiedMetaPartitionBoundaryTest
test/SCU/Operators/UnifiedMetaExtendedRoutingTest.bsv mkUnifiedMetaExtendedRoutingTest
test/SCU/Operators/UnifiedMetaSkewTest.bsv mkUnifiedMetaSkewTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaHigherReshapeTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaGridEndCoverageTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaGridNoPadCoverageTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaGatherCoverageTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaMergeCoverageTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaContextsCoverageTest
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv mkUnifiedMetaZeroContextsTest
test/SCU/elements/ScalarUnitCoverageTest.bsv mkScalarUnitExtractionCoverageTest
test/SCU/elements/ScalarUnitCoverageTest.bsv mkScalarUnitRetileBoundaryTest
test/SCU/elements/ScalarUnitAppendGridCoverageTest.bsv mkScalarUnitRowAppendGridCoverageTest
test/SCU/elements/ScalarUnitAppendGridCoverageTest.bsv mkScalarUnitColAppendGridCoverageTest
TESTS

# Negative runtime tests must reach simulation and reject the precise invalid
# contract. Do not accept a timeout, compiler failure or arbitrary $finish(1).
while IFS='|' read -r file top diagnostic; do
    log="build/shared-meta-checks/$top.log"
    echo "Checking rejection $top"
    make "TOPFILE=$file" "TOPMODULE=$top" b_compile_mono b_link b_sim >"$log" 2>&1 || true
    if ! rg -q 'Bluesim simulation' "$log" || ! rg -q -F "$diagnostic" "$log" || rg -qi '\bFAIL(ED|URE)?\b|Error:' "$log"; then
        tail -60 "$log"
        exit 1
    fi
    echo "PASS expected rejection: $diagnostic"
done <<'REJECTIONS'
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv|mkUnifiedMetaSelectZeroTripTest|ERROR Select requires a positive trip count
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv|mkUnifiedMetaSelectUnequalTripTest|ERROR Select contexts require equal trip counts
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv|mkUnifiedMetaChunkMissingPadTest|ERROR incomplete reshape requires a padding value
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv|mkUnifiedMetaGridEndMissingPadTest|ERROR incomplete reshape requires a padding value
test/SCU/Operators/UnifiedMetaComplexCoverageTest.bsv|mkUnifiedMetaGridDataMissingPadTest|ERROR incomplete reshape requires a padding value
test/SCU/elements/ScalarUnitCoverageTest.bsv|mkScalarUnitExtractionMaskRejectTest|ERROR TiledRetileStreamify filter_mask is unsupported
test/SCU/elements/ScalarUnitCoverageTest.bsv|mkScalarUnitRowAppendBoundsRejectTest|ERROR RowWiseAppend index out of range at matrix boundary
test/SCU/elements/ScalarUnitCoverageTest.bsv|mkScalarUnitColAppendBoundsRejectTest|ERROR ColWiseAppend index out of range at row boundary
REJECTIONS
