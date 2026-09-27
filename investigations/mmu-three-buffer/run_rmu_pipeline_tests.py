#!/usr/bin/env python3
"""Run production-pipeline RMU overlap tests with the source-bound PMU runner."""
import run_pmu_boundary_tests as runner
runner.CASES = {
    f'{kind}{port}': ('RMUPipelineConflictTest', f'mkRMUPipeline{kind.title()}{port}Test',
                      f'PASS: RMU production pipeline overlap data_idx={port} external={int(kind == "external")} backpressure={int(kind != "external" or port == 1)}')
    for kind in ('internal', 'external') for port in (0, 1)
}
runner.CASES['accumulator'] = ('RMUPipelineAccumulatorConflictTest', 'mkRMUPipelineAccumulatorConflictTest',
                               'PASS: accumulator consumed all input Ends before Shuffle reconfiguration')
for port in (0, 1):
    runner.CASES[f'passthrough{port}'] = ('RMUPipelineConflictTest', f'mkRMUPipelinePassthrough{port}Test',
                                        f'PASS: RMU production pipeline overlap data_idx={port} external=0 backpressure=1')
original_manifest = runner.source_manifest
def source_manifest(bsc):
    manifest = original_manifest(bsc)
    manifest['source_digests'][str(runner.Path(__file__).resolve().relative_to(runner.ROOT))] = runner.digest(runner.Path(__file__))
    return manifest
runner.source_manifest = source_manifest
# BSC runtime conflicts may print Error while simulation later reports PASS.
original_validate = runner.validate_output
def validate(output, marker):
    if 'Conflict-free rules' in output or '(R0002)' in output:
        raise RuntimeError('RMU conflict_free assertion failed')
    original_validate(output, marker)
runner.validate_output = validate
if __name__ == '__main__':
    runner.main()
