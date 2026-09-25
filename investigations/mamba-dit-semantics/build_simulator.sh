#!/usr/bin/env bash
# Build a local numerical simulator without modifying global Python packages.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"
mkdir -p step_tl/src/proto
protoc --proto_path=step_tl/step_perf_ir/proto --python_out=step_tl/src/proto \
  step_tl/step_perf_ir/proto/{datatype,func,ops,graph}.proto
(
  cd step_tl/step-perf
  # rustc 1.92 on this machine ICEs when optimizing symbolica 0.16. The simulator
  # stays optimized; only the existing symbolic-algebra dependency uses opt=0.
  PYO3_PYTHON="$(command -v python3.11)" cargo build --release --offline \
    --target-dir "$repo_root/step_tl/step-perf/target" \
    --config 'profile.release.package.symbolica.opt-level=0'
)
python3.11 - <<'PY'
import shutil
import sys
import sysconfig
from pathlib import Path

package = Path('artifacts/step-perf-softplus/python/step_perf')
package.mkdir(parents=True, exist_ok=True)
library = 'libstep_perf.dylib' if sys.platform == 'darwin' else 'libstep_perf.so'
shutil.copy2(Path('step_tl/step-perf/target/release')/library,
             package/('step_perf'+sysconfig.get_config_var('EXT_SUFFIX')))
(package/'__init__.py').write_text('from .step_perf import *\n')
print('Local extension:', package.resolve())
PY
