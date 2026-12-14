"""Composable nearest-neighbor transport for the model evaluation.

These are real STeP relay/compute nodes, not placement-only annotations.
The graph audit checks logical chiplet adjacency. Physical connection-table
occupancy and scheduled port reuse still require the later P&R gate.
"""
from collections import deque
from math import prod
from step_py.ops import (UnaryMap, BinaryMap, Broadcast, LinearOffChipLoad,
                         RandomOffChipLoad, StaticReassemble, Accum, PromoteOuter, Flatten,
                         RetileStreamify, Parallelize, get_stream)
from step_py.utility_ops import ConsumerContext
from step_py.functions import map_fn as F, accum_fn, init_fn
from step_py.datatype import Tile


def split_tile_all(graph, transport, x, *, split_row, chunk, rank, group_id=None):
    """Split a rank-1 tile stream into all equal row/column chunks using standard STeP ops."""
    ph = transport.group_id if group_id is None else group_id
    st = get_stream(x)
    extent = st.stream_dtype.shape[0 if split_row else 1]
    if extent % chunk:
        raise ValueError(f"tile extent {extent} not divisible by chunk {chunk}")
    n = extent // chunk
    if n == 1:
        return [x]
    rt = transport.own(RetileStreamify(graph, x, split_row=split_row, filter_mask=False, chunk=chunk, group_id=ph), rank)
    rt_shape = get_stream(rt).shape
    fl = transport.own(Flatten(graph, rt, 0, len(rt_shape) - 1, group_id=ph), rank) if len(rt_shape) > 1 else rt
    # Decompose wide splits into a binary tree (fanout <= 2) so every Parallelize fits hardware NUM_PORTS=4.
    def _split_tree(stream, count):
        if count == 1:
            return [stream]
        left = count // 2
        right = count - left
        par = transport.own(Parallelize(graph, stream, get_stream(stream).rank, 2, switch_cycles=[left, right], group_id=ph), rank)
        return _split_tree((par, 0), left) + _split_tree((par, 1), right)
    outs = _split_tree(fl, n)
    if len(st.shape) > 1:
        outs = [transport.own(PromoteOuter(graph, o, group_id=ph), rank) for o in outs]
    return outs


def slice_tile_one(graph, transport, x, *, split_row, chunk, index, rank, group_id=None):
    """Extract a single row/column chunk from a rank-1 tile stream without TileLayout."""
    ph = transport.group_id if group_id is None else group_id
    st = get_stream(x)
    extent = st.stream_dtype.shape[0 if split_row else 1]
    if extent % chunk:
        raise ValueError(f"tile extent {extent} not divisible by chunk {chunk}")
    n = extent // chunk
    if not 0 <= index < n:
        raise ValueError(f"slice index {index} out of range 0..{n}")
    if n == 1:
        return x
    rt = transport.own(RetileStreamify(graph, x, split_row=split_row, filter_mask=False, chunk=chunk, group_id=ph), rank)
    rt_shape = get_stream(rt).shape
    fl = transport.own(Flatten(graph, rt, 0, len(rt_shape) - 1, group_id=ph), rank) if len(rt_shape) > 1 else rt
    buckets = []
    keep_port = 0
    if index > 0:
        buckets.append(index)
        keep_port = 1
    buckets.append(1)
    if index + 1 < n:
        buckets.append(n - 1 - index)
    par = transport.own(Parallelize(graph, fl, get_stream(fl).rank, len(buckets), switch_cycles=buckets, group_id=ph), rank)
    for port in range(len(buckets)):
        if port != keep_port:
            transport.own(ConsumerContext(graph, (par, port), group_id=ph), rank)
    out = (par, keep_port)
    if len(st.shape) > 1:
        out = transport.own(PromoteOuter(graph, out, group_id=ph), rank)
    return out


class SpatialTransport:
    def __init__(self, graph, grid_shape, domain=1, group_id=0):
        if len(grid_shape) != 2 or any(type(v) is not int or v < 1 for v in grid_shape):
            raise ValueError("grid_shape must contain two positive integers")
        self.graph = graph
        self.grid_shape = tuple(grid_shape)
        self.count = prod(grid_shape)
        self.domain = domain
        self.group_id = group_id
        self.manifest = []

    def own(self, op, rank):
        return op.on_chiplet(domain=self.domain, shard=rank, grid_shape=self.grid_shape)

    def with_phase(self, group_id):
        """Return a shallow transport handle sharing graph/manifest with a new phase."""
        other = SpatialTransport(self.graph, self.grid_shape, self.domain, group_id)
        other.manifest = self.manifest
        return other

    def rank(self, stream):
        node = stream[0] if isinstance(stream, tuple) else stream
        p = node.chiplet_placement
        if p is None or p.domain != self.domain or p.grid_shape != self.grid_shape:
            raise ValueError("stream must have ownership in this transport domain")
        return p.shard

    def load(self, tensor, name, rank):
        if tensor.ndim != 2:
            raise ValueError("matrix load requires a two-dimensional tensor")
        op = self.own(LinearOffChipLoad(tensor.contiguous(), (0,), (1,),
                                       *tensor.shape, 1, group_id=self.group_id), rank)
        self.graph.add_node(op)
        self.manifest.append(dict(name=name, rank=rank, elements=tensor.numel(),
                                  node_id=op.instance_id))
        return op

    def route(self, stream, destination):
        if type(destination) is not int or not 0 <= destination < self.count:
            raise ValueError("destination outside grid")
        rank = self.rank(stream)
        cols = self.grid_shape[1]
        while rank != destination:
            y, x = divmod(rank, cols)
            dy, dx = divmod(destination, cols)
            rank += (1 if dx > x else -1) if x != dx else (cols if dy > y else -cols)
            relay = self.own(Broadcast(self.graph, stream, 1,
                                      group_id=self.group_id), rank)
            stream = (relay, 0)
        return stream

    def _tree(self, root):
        if not 0 <= root < self.count:
            raise ValueError("root outside grid")
        children = {r: [] for r in range(self.count)}
        queue = deque([root])
        seen = {root}
        cols = self.grid_shape[1]
        order = []
        while queue:
            rank = queue.popleft()
            order.append(rank)
            y, x = divmod(rank, cols)
            for yy, xx in ((y, x+1), (y, x-1), (y+1, x), (y-1, x)):
                if not (0 <= yy < self.grid_shape[0] and 0 <= xx < cols):
                    continue
                child = yy*cols+xx
                if child not in seen:
                    seen.add(child)
                    children[rank].append(child)
                    queue.append(child)
        return children, order

    def broadcast(self, stream):
        root = self.rank(stream)
        children, order = self._tree(root)
        incoming = {root: stream}
        local = {}
        for rank in order:
            targets = children[rank]
            if not targets:
                local[rank] = incoming[rank]
                continue
            # Binary cascades keep fanout bounded even at an interior root.
            source = incoming[rank]
            for index, child in enumerate(targets):
                split = self.own(Broadcast(self.graph, source, 2,
                                          group_id=self.group_id), rank)
                incoming[child] = self.route((split, 0), child)
                source = (split, 1)
            local[rank] = source
        return local

    def reduce_sum(self, streams, root=0):
        if set(streams) != set(range(self.count)):
            raise ValueError("one partial per chiplet is required")
        if any(self.rank(s) != rank for rank, s in streams.items()):
            raise ValueError("partial owner does not match rank")
        children, order = self._tree(root)
        reduced = {}
        for rank in reversed(order):
            value = streams[rank]
            for child in children[rank]:
                incoming = self.route(reduced[child], rank)
                value = self.own(BinaryMap(self.graph, value, incoming, F.Add(),
                                          False, 1024, group_id=self.group_id), rank)
            reduced[rank] = value
        return reduced[root]

    def column_parallel(self, stream, weight, name):
        """Partition output rows of weight[N,K]; return one output shard/rank."""
        if weight.ndim != 2 or weight.shape[0] % self.count:
            raise ValueError("output width must divide evenly across chiplets")
        local = self.broadcast(stream)
        width = weight.shape[0] // self.count
        outputs = {}
        for rank in range(self.count):
            w = self.load(weight[rank*width:(rank+1)*width], f"{name}.{rank}", rank)
            outputs[rank] = self.own(BinaryMap(self.graph, local[rank], w,
                F.Matmul(True), False, 1024, group_id=self.group_id), rank)
        return outputs

    def row_parallel(self, streams, weight, name, root=0):
        """Partition input columns of weight[N,K], then neighbor-reduce."""
        if weight.ndim != 2 or weight.shape[1] % self.count:
            raise ValueError("input width must divide evenly across chiplets")
        if set(streams) != set(range(self.count)):
            raise ValueError("one input shard per chiplet is required")
        width = weight.shape[1] // self.count
        outputs = {}
        for rank in range(self.count):
            if self.rank(streams[rank]) != rank:
                raise ValueError("input shard on wrong chiplet")
            w = self.load(weight[:, rank*width:(rank+1)*width], f"{name}.{rank}", rank)
            outputs[rank] = self.own(BinaryMap(self.graph, streams[rank], w,
                F.Matmul(True), False, 1024, group_id=self.group_id), rank)
        return self.reduce_sum(outputs, root)

    def _dynamic_weight(self, tensor, indices, name, rank):
        """Retain all experts; each runtime index selects this chiplet's shard."""
        if tensor.ndim != 3:
            raise ValueError("dynamic weights must have shape [experts, output, input]")
        op = self.own(RandomOffChipLoad(self.graph, tensor.contiguous(), indices,
            tensor.shape[-2], tensor.shape[-1], 0, 1, group_id=self.group_id), rank)
        self.manifest.append(dict(name=name, rank=rank, node_id=op.instance_id,
            resident_elements=tensor.numel(), elements_per_request=tensor.shape[-2]*tensor.shape[-1],
            expert_count=tensor.shape[0], dynamic=True))
        return op

    def dynamic_column_parallel(self, stream, indices, weight, name):
        """One activation and one runtime expert ID per event, output-sharded."""
        if weight.ndim != 3 or weight.shape[1] % self.count:
            raise ValueError("expert output width must divide evenly across chiplets")
        local = self.broadcast(stream)
        ids = self.broadcast(indices)
        width = weight.shape[1] // self.count
        outputs = {}
        for rank in range(self.count):
            w = self._dynamic_weight(weight[:, rank*width:(rank+1)*width],
                                     ids[rank], f"{name}.{rank}", rank)
            outputs[rank] = self.own(BinaryMap(self.graph, local[rank], w,
                F.Matmul(True), False, 1024, group_id=self.group_id), rank)
        return outputs

    def dynamic_row_parallel(self, streams, indices, weight, name, root=0):
        """Input-sharded expert weights with a neighbor reduction per event."""
        if weight.ndim != 3 or weight.shape[2] % self.count:
            raise ValueError("expert input width must divide evenly across chiplets")
        if set(streams) != set(range(self.count)):
            raise ValueError("one input shard per chiplet is required")
        ids = self.broadcast(indices)
        width = weight.shape[2] // self.count
        outputs = {}
        for rank in range(self.count):
            if self.rank(streams[rank]) != rank:
                raise ValueError("input shard on wrong chiplet")
            w = self._dynamic_weight(weight[:, :, rank*width:(rank+1)*width],
                                     ids[rank], f"{name}.{rank}", rank)
            outputs[rank] = self.own(BinaryMap(self.graph, streams[rank], w,
                F.Matmul(True), False, 1024, group_id=self.group_id), rank)
        return self.reduce_sum(outputs, root)

    def gather_columns(self, streams, root=0):
        """Concatenate one equal-width row tile/rank, preserving rank order.

        Rows gather right-to-left; column zero then gathers bottom-to-top.
        Each inter-chiplet edge is a neighbor hop carrying an ordered stream.
        Only the final root packs the output row; no identity-matrix constants.
        This entry point handles a single row invocation, not a repeated wave.
        """
        if set(streams) != set(range(self.count)):
            raise ValueError("one output shard per chiplet is required")
        dtype = get_stream(streams[0]).stream_dtype
        original_shape = get_stream(streams[0]).shape
        if not isinstance(dtype, Tile) or dtype.shape[0] != 1:
            raise ValueError("column gather requires row tiles")
        for rank, stream in streams.items():
            s = get_stream(stream)
            if (self.rank(stream) != rank or s.shape != original_shape or
                    s.shape != (1,1) or s.stream_dtype != dtype):
                raise ValueError("column gather requires one equal row tile per owner")
        rows, cols = self.grid_shape
        def merge(left, right, rank, left_count, right_count):
            return self.own(StaticReassemble(self.graph,
                [left, self.route(right, rank)], 1,
                switch_cycles=[left_count, right_count], group_id=self.group_id), rank)
        row_streams = []
        for y in range(rows):
            tail = streams[y*cols+cols-1]
            for x in range(cols-2, -1, -1):
                rank = y*cols+x
                tail = merge(streams[rank], tail, rank, 1, cols-x-1)
            row_streams.append(tail)
        tail = row_streams[-1]
        for y in range(rows-2, -1, -1):
            tail = merge(row_streams[y], tail, y*cols, cols, (rows-y-1)*cols)
        tail = self.route(tail, root)
        tail = self.own(PromoteOuter(self.graph,tail,group_id=self.group_id),root)
        # Reassembly preserves each shard's stop token. Collapse those inner
        # boundaries while retaining the final stream boundary before packing.
        tail = self.own(Flatten(self.graph,tail,0,1,group_id=self.group_id),root)
        tail = self.own(PromoteOuter(self.graph,tail,group_id=self.group_id),root)
        output_dtype = Tile(dtype.tile_dtype, (1, dtype.shape[1]*self.count))
        packed = self.own(Accum(self.graph,tail,output_dtype,accum_fn.RetileCol(),
            init_fn.Empty((1,0),dtype.tile_dtype),1,False,1024,
            group_id=self.group_id),root)
        return packed

    def audit(self):
        """Reject missing ownership and every non-neighbor graph edge."""
        for node in self.graph:
            self.rank(node)
        crossings = []
        cols = self.grid_shape[1]
        for a, b in self.graph.edges():
            ra, rb = self.rank(a), self.rank(b)
            distance = abs(ra//cols-rb//cols) + abs(ra%cols-rb%cols)
            if distance > 1:
                raise ValueError(f"non-neighbor edge {a.instance_id}->{b.instance_id}")
            if distance:
                crossings.append(dict(source=a.instance_id, destination=b.instance_id,
                                      source_rank=ra, destination_rank=rb))
        return dict(grid_shape=self.grid_shape, connections_per_physical_link=20,
                    physical_capacity_verified=False, crossings=crossings,
                    nodes=len(self.graph))

    def finalize_fanout(self):
        """Give every consumer its own channel, including reused output ports.

        The general rewrite skips Broadcast nodes, so a relay's output reused
        by two later consumers needs explicit splitting here. Discover uses
        from input references rather than the node's total outgoing degree.
        """
        uses = {}
        for node in list(self.graph):
            if self.graph.in_degree(node) == 0:
                continue
            for source in node.input_list:
                uses.setdefault(source, []).append(node)
        for source, consumers in uses.items():
            if len(consumers) < 2:
                continue
            producer = source[0] if isinstance(source, tuple) else source
            rank = self.rank(source)
            branch = source
            for index, consumer in enumerate(consumers):
                if index == len(consumers)-1:
                    replacement = branch
                else:
                    split = self.own(Broadcast(self.graph, branch, 2,
                                              group_id=producer.group_id), rank)
                    replacement = (split, 0)
                    branch = (split, 1)
                consumer.replace_input(source, replacement)
                self.graph.remove_edge(producer, consumer)
                self.graph.add_edge(replacement[0], consumer)
        return self.graph
