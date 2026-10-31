"""Choose a nearer audited grouping; PNR still revalidates every current node."""
import json
import re
from pathlib import Path


def select_recent_hint(root: Path, out: Path, batch: int, current: str | None) -> str | None:
    legacy = str(root / 'validation/direct-b2-overlap-v1-repaired-packing.json')
    if current not in (None, legacy):
        return current
    match = re.fullmatch(r'(.+)_b(\d+)_overlap1', out.name)
    if not match or int(match[2]) != batch or batch <= 4:
        return current
    for previous in sorted((b for b in (4, 8) if b < batch), reverse=True):
        hw = out.parent / f'{match[1]}_b{previous}_overlap1' / 'hwsim'
        try:
            links = json.loads((hw / 'native-link-audit.json').read_text())
            spatial = json.loads((hw / 'spatial-attention-routes.json').read_text())
            addresses = json.loads((hw / 'generated-address-audit.json').read_text())
            checks = spatial['validation']
            required = ('ownership', 'query_forwarding', 'reduction_edges', 'reduction_buffer_locality', 'kv_reader_ownership')
            if not (links['all_cross_chiplet_neighbors'] is True and addresses['passed'] is True
                    and all(checks.get(k) is True for k in required)):
                continue
            for filename in ('packing-snapshot.json.repaired.json', 'packing-snapshot.json'):
                candidate = hw / filename
                if candidate.is_file():
                    snapshot = json.loads(candidate.read_text())
                    if snapshot.get('version') == 1 and snapshot.get('score', {}).get('overflow') == 0:
                        return str(candidate)
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return current
