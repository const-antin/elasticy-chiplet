"""Explicit phase metadata/barriers and graph-derived live-cut accounting."""
from math import prod
from probe import Step, mf
from step_py.ops import (Bufferize, Streamify, OffChipStore, RetileStreamify,
                         Flatten, Parallelize, Reshape, get_stream)


class PhasedStep(Step):
    def __init__(self, tensor_parallel=1, phase_parallel_caps=None):
        if type(tensor_parallel) is not int or tensor_parallel < 1:
            raise ValueError('tensor_parallel must be a positive integer')
        super().__init__()
        self.tensor_parallel = tensor_parallel
        self.phase_parallel_caps = phase_parallel_caps or {}
        self.g.graph['tensor_parallel_gemms'] = []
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

    def mm(self, a, b, transpose=False):
        if not transpose:
            raise ValueError('Phased GEMMs require an explicit transposed RHS')
        sa, sb = get_stream(a), get_stream(b)
        m, k = sa.stream_dtype.shape
        n, kb = sb.stream_dtype.shape
        if k != kb or sa.shape != sb.shape:
            raise ValueError('Tensor parallel helper requires matching matrix streams')
        # Retain exact shapes. Small/odd reductions cannot use sixteen
        # tile-aligned K shards; report their actual width explicitly.
        limit = min(self.tensor_parallel, self.phase_parallel_caps.get(self.phase, self.tensor_parallel))
        # Widen projections, not narrow selection/rotary/recurrence work.
        degree = next((p for p in range(limit, 1, -1)
                       if k >= 256 and self.tensor_parallel % p == 0 and k % (16*p) == 0), 1)
        record = dict(phase=self.phase, m=m, n=n, k=k, requested=self.tensor_parallel,
                      degree=degree, shard_k=k//degree, compute_node_ids=[])
        self.g.graph['tensor_parallel_gemms'].append(record)
        def compute(x, w, lane):
            node = self.b(mf.Matmul(True), x, w)
            self.g.nodes[node]['tensor_parallel_lane'] = lane
            record['compute_node_ids'].append(node.instance_id)
            return node
        if degree == 1:
            return compute(a, b, 0)
        def split(x):
            chunks = RetileStreamify(self.g, x, split_row=False, chunk=k//degree,
                                     group_id=self.phase)
            flat = Flatten(self.g, chunks, 0, chunks.stream.rank, group_id=self.phase)
            route = Parallelize(self.g, flat, parallelize_rank=0,
                                num_consumers=degree, group_id=self.phase)
            shards = []
            for lane in range(degree):
                shard = (route, lane)
                # Restore from outside in using only rank-zero splits; the
                # hardware downtiler does not preserve higher-rank reshapes.
                for axis in range(sa.rank):
                    shard = Reshape(self.g, shard, chunk_size=prod(sa.shape[axis+1:]), reshape_rank=0,
                                    write_back_mu=False, group_id=self.phase)
                shards.append(shard)
            return shards
        partials = [compute(x, w, lane) for lane, (x, w) in
                    enumerate(zip(split(a), split(b)))]
        # A balanced explicit all-reduce, not a hidden simulator reduction.
        while len(partials) > 1:
            partials = [self.add(partials[i], partials[i+1])
                        if i+1 < len(partials) else partials[i]
                        for i in range(0, len(partials), 2)]
        return partials[0]

    def materialize(self, x):
        """Hold each logical tile on a reconverging path in a PMU FIFO.

        The singleton prevents the numerical storing-buffer model from
        collecting all loop iterations before releasing the first one.
        Hardware passthrough preserves tokens and can release tiles early.
        """
        split = get_stream(x).shape[-1] != 1
        if split:
            x = Reshape(self.g, x, chunk_size=1, reshape_rank=0,
                        write_back_mu=False, group_id=self.phase)
        buf = Bufferize(self.g, x, rank=1, passthrough=True, group_id=self.phase)
        result = Streamify(self.g, buf, repeat_factor=[], rank=1, group_id=self.phase)
        return Flatten(self.g, result, 0, 1, group_id=self.phase) if split else result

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
