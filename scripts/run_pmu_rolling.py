#!/usr/bin/env python3
"""Run persistent regular-PMU buffering and interleaved-request Bluesim controls."""
from run_pmu_double_buffer import ROOT, main

if __name__ == '__main__':
    main(default_cases=['rolling_single','paired_two','rolling_two','rolling_four','fast_memory_two','balanced_four','sustainable_four'],
         default_output=ROOT/'examples/chiplet_overlap/out/rolling_regular')
