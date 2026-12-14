"""Portable frozen-schema lookup; explicit overrides fail rather than fall back."""
import os
from pathlib import Path
import shutil


def compiler_schema(compiler_root=None):
    if os.environ.get('FRONTIER_PROTO_SCHEMA'):
        schema = Path(os.environ['FRONTIER_PROTO_SCHEMA'])
    elif compiler_root is not None or os.environ.get('FRONTIER_HWSIM_ROOT'):
        schema = Path(compiler_root or os.environ['FRONTIER_HWSIM_ROOT']) / 'step_perf_ir/proto'
    else:
        workspace = Path(__file__).resolve().parents[2]
        candidates = [workspace.parent / 'elasticy-chiplet/hwsim/step_perf_ir/proto',
                      workspace / 'hwsim/step_perf_ir/proto']
        schema = next((p for p in candidates if (p / 'graph.proto').is_file()), candidates[0])
    if not (schema / 'graph.proto').is_file():
        raise FileNotFoundError(f'Missing graph.proto under {schema}; set FRONTIER_PROTO_SCHEMA or FRONTIER_HWSIM_ROOT')
    return schema.resolve()


def protoc_binary():
    override = os.environ.get('PROTOC')
    if override:
        resolved = shutil.which(override)
        if not resolved:
            raise FileNotFoundError(f'PROTOC is not executable: {override}')
        return resolved
    local = Path('/tmp/midfill-protoc/bin/protoc')
    if local.is_file() and os.access(local, os.X_OK):
        return str(local)
    resolved = shutil.which('protoc')
    if not resolved:
        raise FileNotFoundError('Install protobuf-compiler or set PROTOC')
    return resolved
