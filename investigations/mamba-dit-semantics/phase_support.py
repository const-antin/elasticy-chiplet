"""Explicit phase metadata/barriers and graph-derived live-cut accounting."""
from probe import Step
from step_py.ops import Bufferize, Streamify, OffChipStore


class PhasedStep(Step):
    def __init__(self):
        super().__init__()
        self.phase = None
        self.g.graph['phases'] = {}

    def begin(self, phase, name):
        names = self.g.graph['phases']
        if phase in names and names[phase] != name:
            raise ValueError('Conflicting phase name')
        names[phase] = name
        self.phase = phase

    def _tag(self, node):
        if self.phase is None:
            raise ValueError('Call begin before creating operators')
        node.group_id = self.phase
        return node

    def load(self, x): return self._tag(super().load(x))
    def u(self, fn, x): return self._tag(super().u(fn, x))
    def b(self, fn, a, b): return self._tag(super().b(fn, a, b))

    def store(self, name, x):
        OffChipStore(self.g, x, par_dispatch=2048, store_file_name=name, group_id=self.phase)

    def handoff(self, values, next_phase, name):
        """Materialize complete tile streams in producer; consume in next phase."""
        buffers = {}
        for label, value in values.items():
            # These semantic probes use exactly one tile for the entire tensor.
            # One buffered axis therefore materializes the complete activation.
            # It also avoids the backend's singleton rank>1 stop-token bug.
            if value.stream.rank <= 0 or any(dim != 1 for dim in value.stream.shape):
                raise ValueError('Phase helper currently requires a whole-tensor single-tile stream')
            rank = 1
            buff = Bufferize(self.g, value, rank=rank, group_id=self.phase)
            self.g.nodes[buff]['cut_tensor'] = label
            buffers[label] = (buff, rank)
        self.begin(next_phase, name)
        return {label: Streamify(self.g, buff, repeat_factor=[], rank=rank, group_id=self.phase)
                for label, (buff, rank) in buffers.items()}


def phase_report(graph):
    """Exact logical tensor payload live at each declared cut, not PMU capacity.

    Counts each producer output once per cut, including bypasses. Rejects backward
    dependencies and undeclared groups; all model cuts must be explicit buffers.
    Constant/weight crossings therefore cause a failure rather than disappearing
    from the accounting. Includes float32 payload, excludes protocol/allocator overhead.
    """
    phases = graph.graph['phases']
    order = {gid: i for i, gid in enumerate(phases)}
    for node in graph:
        if node.group_id not in order:
            raise ValueError(f'Undeclared group_id {node.group_id}')
    crossings = []
    seen = set()
    for src, dst in graph.edges():
        a, b = src.group_id, dst.group_id
        if a == b:
            continue
        if order[a] >= order[b]:
            raise ValueError('Backward phase dependency')
        if not isinstance(src, Bufferize) or not isinstance(dst, Streamify):
            raise ValueError(f'Non-buffered phase crossing: {type(src).__name__} -> {type(dst).__name__}')
        key = (src.instance_id, b)
        if key in seen:
            continue
        seen.add(key)
        size = int(src.stream.total_elements() * src.stream.stream_dtype.size_in_bytes())
        crossings.append(dict(producer_id=src.instance_id, consumer_id=dst.instance_id,
                              producer_type=type(src).__name__, source_phase=a, target_phase=b,
                              tensor=graph.nodes[src].get('cut_tensor', 'unnamed'), bytes=size,
                              tile_shape=list(src.stream.stream_dtype.buff_dtype.shape)))
    cuts = []
    for index, gid in enumerate(phases):
        if index == len(phases)-1:
            break
        live = {x['producer_id']: x for x in crossings
                if order[x['source_phase']] <= index < order[x['target_phase']]}
        cuts.append(dict(after_phase=gid, after_name=phases[gid],
                         live_bytes=sum(x['bytes'] for x in live.values()),
                         tensors=[x['tensor'] for x in live.values()]))
    return dict(phases=phases, crossings=crossings, cuts=cuts,
                max_live_bytes=max((x['live_bytes'] for x in cuts), default=0),
                accounting='logical live activation payload; excludes PMU allocation, weights reloaded per phase, and off-chip diagnostic outputs')
