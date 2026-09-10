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
TESTS
