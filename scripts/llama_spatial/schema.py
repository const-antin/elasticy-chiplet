"""Use the caller's generated schema, never a hard-coded experiment directory."""
import os
import sys
from pathlib import Path

root = Path(os.environ.get("LLAMA_SCHEMA_ROOT", Path(__file__).resolve().parents[2] / "step_tl/src"))
sys.path[:0] = [str(root), str(root / "proto")]
from proto import graph_pb2
