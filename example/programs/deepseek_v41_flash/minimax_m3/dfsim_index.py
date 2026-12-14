"""Fail-closed lowering of the frozen MiniMax block-selection subgraph.

Only selection, integer index generation, pin/valid predicates, and bounded
block expansion are replaced. Live score computation and owner-read consumers
retain their original graph nodes. This adapter requires real constant sidecars.
"""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import numpy as np
from proto_paths import compiler_schema, protoc_binary
from google.protobuf import descriptor_pb2, descriptor_pool, message_factory


def read_graph(path):
    schema = compiler_schema()
    with tempfile.TemporaryDirectory() as temp:
        output = Path(temp) / "schema.pb"
        subprocess.run([protoc_binary(), f"--proto_path={schema}",
                        "--include_imports", f"--descriptor_set_out={output}",
                        "graph.proto"], check=True)
        desc = descriptor_pb2.FileDescriptorSet.FromString(output.read_bytes())
    pool = descriptor_pool.DescriptorPool()
    for item in desc.file:
        pool.Add(item)
    cls = message_factory.GetMessageClass(pool.FindMessageTypeByName("step_perf_ir.ProgramGraph"))
    return cls.FromString(path.read_bytes())


class Match:
    def __init__(self, graph, directory):
        self.graph, self.directory = graph, directory
        self.nodes = {n.id: n for n in graph.operators}

    def strip(self, ref):
        while self.nodes[ref[0]].WhichOneof("op_type") == "broadcast":
            b = self.nodes[ref[0]].broadcast
            ref = (b.input_id, b.stream_idx)
        return ref

    def unary(self, ref, function):
        ref = self.strip(ref)
        n = self.nodes[ref[0]]
        assert ref[1] == 0 and n.WhichOneof("op_type") == "unarymap", (ref, function)
        u = n.unarymap
        assert u.func.WhichOneof("elem_elem_fn") == function, (n.id, function)
        return (u.input_id, u.stream_idx), getattr(u.func, function)

    def binary(self, ref, function):
        ref = self.strip(ref)
        n = self.nodes[ref[0]]
        assert ref[1] == 0 and n.WhichOneof("op_type") == "binarymap", (ref, function)
        b = n.binarymap
        assert b.func.WhichOneof("elem_elem_fn") == function, (n.id, function)
        if function == "matmul":
            assert not b.func.matmul.weight_transposed
        return (b.input_id1, b.stream_idx1), (b.input_id2, b.stream_idx2)

    def constant(self, ref):
        while True:
            ref = self.strip(ref)
            n = self.nodes[ref[0]]
            kind = n.WhichOneof("op_type")
            if kind in ("flatten", "repeat_static"):
                op = getattr(n, kind)
                ref = (op.input_id, op.stream_idx)
            else:
                break
        assert kind in ("linear_off_chip_load", "metadata_gen"), n.name
        data = np.load(self.directory / getattr(n, kind).npy_path)
        return data

    def expect(self, ref, value):
        assert np.array_equal(self.constant(ref), np.asarray(value, dtype=np.float32)), ref

    def scaled(self, ref, scale):
        source, op = self.unary(ref, "mul_constant")
        assert op.constant_float == scale
        return source

    def biased(self, ref, bias):
        source, op = self.unary(ref, "add_constant")
        assert op.constant_float == bias
        return source

    def lifted(self, ref, row):
        selector, value = self.binary(ref, "matmul")
        self.expect(selector, [[1.], [0.]] if row == 0 else [[0.], [1.]])
        return value

    def same(self, a, b):
        assert self.strip(a) == self.strip(b), (a, b)

    def mask_scalar(self, ref):
        """log([predicate;ones]), with a proven selector and ID-row constant."""
        source, _ = self.unary(ref, "log")
        lifted, ones = self.binary(source, "add")
        self.expect(ones, [[0.], [1.]])
        return self.lifted(lifted, 0)


def adapt_index(path):
    path = Path(path).resolve()
    graph = read_graph(path)
    m = Match(graph, path.parent)
    next_id = max(m.nodes) + 1
    proofs, old_id_scans, folds = [], set(), {}
    scans = [n for n in graph.operators if n.WhichOneof("op_type") == "scan"
             and n.scan.func1.WhichOneof("elem_elem_fn") == "merge_topk"]
    assert scans, "no original MiniMax bounded block selectors"

    def exact(node, kind, refs, widths, k=0, padded=0):
        node.ClearField(node.WhichOneof("op_type"))
        x = node.exact_topk
        x.kind = kind
        x.input_ids.extend(r[0] for r in refs)
        x.input_stream_indices.extend(r[1] for r in refs)
        x.widths.extend(widths)
        x.k, x.padded_width = k, padded
        node.name = f"ExactTopK_{node.id}"
        return x

    for scan_node in scans:
        scan = scan_node.scan
        assert scan.inclusive and not scan.HasField("input_id2") and not scan.HasField("func2")
        assert scan.init_func.WhichOneof("init_fn") == "constant"
        assert scan.init_func.constant.value == -float("inf")
        assert (scan.dtype_a.f32.row_static, scan.dtype_a.f32.col_static) == (2, 1)
        k = scan.func1.merge_topk.k
        pair = (scan.input_id1, scan.stream_idx1)
        pinned_pair, valid_bias = m.binary(pair, "add")
        raw_pair, pin_bias = m.binary(pinned_pair, "add")
        score_lift, id_lift = m.binary(raw_pair, "add")
        score, ids = m.lifted(score_lift, 0), m.lifted(id_lift, 1)
        # The exact source clamps -inf to a finite floor before row lifting.
        _, floor = m.binary(score, "max")
        m.expect(floor, [[-np.finfo(np.float32).max]])
        valid_ids, last = m.binary(m.mask_scalar(valid_bias), "leq")
        m.same(valid_ids, ids)
        limit = int(m.constant(last).item())
        assert float(limit) == float(m.constant(last).item()) and 0 <= limit < 2**24
        current = m.scaled(m.biased(m.mask_scalar(m.scaled(pin_bias, -1.)), 1.), -1.)
        le, ge = m.binary(current, "mul")
        a, b = m.binary(le, "leq")
        m.same(a, ids)
        assert m.constant(b).item() == limit
        a, b = m.binary(ge, "leq")
        m.same(m.scaled(a, -1.), ids)
        assert m.constant(m.scaled(b, -1.)).item() == limit
        raw, add = m.unary(ids, "add_constant")
        offset = int(add.constant_float)
        assert offset == add.constant_float and offset >= 0
        raw = m.strip(raw)
        assert raw[1] == 1
        original_id_scan = m.nodes[raw[0]].scan
        assert original_id_scan.func1.WhichOneof("elem_elem_fn") == "add"
        assert original_id_scan.init_func.WhichOneof("init_fn") == "zero"
        assert original_id_scan.inclusive and not original_id_scan.HasField("func2")
        stride = int(m.constant((original_id_scan.input_id1, original_id_scan.stream_idx1)).item())
        assert stride > 0
        count = int(m.constant((scan.ctr_id, scan.ctr_stream_idx)).item())
        assert count == int(m.constant((original_id_scan.ctr_id, original_id_scan.ctr_stream_idx)).item())
        assert offset + (count - 1) * stride < 2**24
        takes = [n for n in graph.operators if n.WhichOneof("op_type") == "take_last"
                 and m.strip((n.take_last.input_id, n.take_last.stream_idx)) == (scan_node.id, 0)]
        assert len(takes) == 1
        take = takes[0]
        pair_node = m.nodes[m.strip(pair)[0]]
        counter = graph.operators.add(id=next_id, name="ExactBlockCounter", parallel_factor=1)
        next_id += 1
        counter.group_id = pair_node.group_id
        if pair_node.HasField("chiplet_placement"):
            counter.chiplet_placement.CopyFrom(pair_node.chiplet_placement)
        counter.counter.max = count
        counter.counter.dtype.u64.row_static = counter.counter.dtype.u64.col_static = 1
        counter.out_stream_shape.extend(pair_node.out_stream_shape)
        m.nodes[counter.id] = counter
        packed = exact(pair_node, 0, [score, (counter.id, 0)], [1])
        packed.id_offset, packed.id_stride = offset, stride
        packed.valid_max_id = packed.pinned_id = limit
        exact(take, 2, [(pair_node.id, 0), (scan.ctr_id, scan.ctr_stream_idx)], [1], k)
        folds[take.id] = k
        old_id_scans.add(raw[0])
        proofs.append(dict(scan=scan_node.id, fold=take.id, pack=pair_node.id,
                           score=list(score), offset=offset, stride=stride,
                           count=count, valid_max_id=limit, pinned_id=limit, k=k))

    # Merge existing local candidates through the original neighbor transport.
    for n in graph.operators:
        if n.WhichOneof("op_type") == "binarymap" and n.binarymap.func.WhichOneof("elem_elem_fn") == "merge_topk":
            b = n.binarymap
            k = b.func.merge_topk.k
            refs = [(b.input_id1, b.stream_idx1), (b.input_id2, b.stream_idx2)]
            assert all(folds[m.strip(ref)[0]] == k for ref in refs)
            exact(n, 1, refs, [k, k], k)
            folds[n.id] = k

    expansion_proofs = []
    for n in list(graph.operators):
        if n.WhichOneof("op_type") != "unarymap" or n.unarymap.func.WhichOneof("elem_elem_fn") != "topk_ids_to_u64":
            continue
        ids_u = n.unarymap
        padded = ids_u.func.topk_ids_to_u64.padded_width
        tokens = m.lifted((ids_u.input_id, ids_u.stream_idx), 1)
        expanded, offsets = m.binary(tokens, "add")
        scaled, matrix = m.binary(expanded, "matmul")
        extracted, op = m.unary(scaled, "mul_constant")
        block = int(op.constant_float)
        assert block == op.constant_float and block > 0
        state, extract = m.unary(extracted, "extract_rows")
        assert extract.start == 1 and extract.count == 1
        state = m.strip(state)
        k = folds[state[0]]
        expected = np.zeros((k, k * block), dtype=np.float32)
        for j in range(k):
            expected[j, j * block:(j + 1) * block] = 1
        m.expect(matrix, expected)
        m.expect(offsets, np.tile(np.arange(block, dtype=np.float32), k)[None, :])
        promotes = [p for p in graph.operators if p.WhichOneof("op_type") == "promote_outer"
                    and p.promote_outer.input_id == n.id]
        assert len(promotes) == 1
        promote = promotes[0]
        retiles = [r for r in graph.operators if r.WhichOneof("op_type") == "retile_streamify"
                   and r.retile_streamify.input_id == promote.id]
        assert len(retiles) == 1 and retiles[0].retile_streamify.chunk == 1
        promote.promote_outer.input_id, promote.promote_outer.stream_idx = state
        promote.promote_outer.dtype.Clear()
        promote.promote_outer.dtype.f32.row_static = 1
        promote.promote_outer.dtype.f32.col_static = k
        # Fuse PromoteOuter + RetileStreamify: together they introduce the
        # token axis. IDS already introduces that axis from the candidate
        # state. Keeping PromoteOuter would duplicate one physical axis.
        # Logical t_st still gains one; consume_rank would incorrectly remove
        # it, because physical Promote does not increment logical t_st.
        assert promote.out_stream_shape[-1].static == 1
        output = exact(retiles[0], 3, [state], [k], padded=padded)
        output.id_expansion = block
        expansion_proofs.append(dict(ids=retiles[0].id, state=state[0], block=block, k=k, padded=padded))
    assert expansion_proofs

    def ports(n):
        op = getattr(n, n.WhichOneof("op_type"))
        if n.WhichOneof("op_type") == "exact_topk":
            return [(v, op, "input_stream_indices", j, op.input_stream_indices[j])
                    for j, v in enumerate(op.input_ids)]
        result = []
        for field in op.DESCRIPTOR.fields:
            name = field.name
            if name == "input_id_list":
                for j, v in enumerate(op.input_id_list):
                    result.append((v, op, "input_stream_idx_list", j, op.input_stream_idx_list[j]))
                continue
            if not (name.endswith("_id") or name in ("input_id1", "input_id2")):
                continue
            if field.has_presence and not op.HasField(name):
                continue
            if name in ("input_id1", "input_id2"):
                port = "stream_idx" + name[-1]
            elif name == "input_id":
                port = "stream_idx" if "stream_idx" in op.DESCRIPTOR.fields_by_name else "input_stream_idx"
            else:
                port = name[:-3] + "_stream_idx"
            if port not in op.DESCRIPTOR.fields_by_name:
                port = None
            result.append((getattr(op, name), op, port, None, getattr(op, port) if port else 0))
        return result

    roots = []
    for n in graph.operators:
        kind = n.WhichOneof("op_type")
        if kind in ("off_chip_store", "random_off_chip_store", "dyn_off_chip_store"):
            roots.append(n.id)
        elif kind == "consumer_context":
            if m.strip((n.consumer_context.input_id, n.consumer_context.stream_idx))[0] not in old_id_scans:
                roots.append(n.id)
    live, todo = set(), roots
    while todo:
        i = todo.pop()
        if i in live:
            continue
        live.add(i)
        todo.extend(r[0] for r in ports(m.nodes[i]))
    kept = [n for n in graph.operators if n.id in live]
    del graph.operators[:]
    graph.operators.extend(kept)
    candidate_widths = {n.id: (n.exact_topk.widths[0] if n.exact_topk.kind == 0 else n.exact_topk.k)
                        for n in graph.operators
                        if n.WhichOneof("op_type") == "exact_topk" and n.exact_topk.kind != 3}
    for _ in range(len(graph.operators)):
        changed = False
        for n in graph.operators:
            if n.WhichOneof("op_type") != "broadcast" or n.broadcast.input_id not in candidate_widths:
                continue
            width = candidate_widths[n.broadcast.input_id]
            if n.id not in candidate_widths:
                candidate_widths[n.id] = width
                changed = True
            n.broadcast.dtype.Clear()
            n.broadcast.dtype.f32.row_static, n.broadcast.dtype.f32.col_static = 1, width
        if not changed:
            break
    # Compact retained Broadcast output ports after dead index arithmetic drops.
    nodes = {n.id: n for n in graph.operators}
    uses = {}
    for n in graph.operators:
        for source, op, field, index, value in ports(n):
            uses.setdefault(source, []).append((op, field, index, value))
    for source, refs in uses.items():
        if source not in nodes or nodes[source].WhichOneof("op_type") != "broadcast":
            continue
        active_ports = sorted(set(r[3] for r in refs))
        nodes[source].broadcast.num_consumers = len(active_ports)
        for op, field, index, old in refs:
            if index is not None:
                getattr(op, field)[index] = active_ports.index(old)
            elif field is None:
                assert active_ports.index(old) == 0
            else:
                setattr(op, field, active_ports.index(old))
    original = path.read_bytes()
    path.with_name("graph.stage2.pb").write_bytes(original)
    path.write_bytes(graph.SerializeToString())
    report = dict(source_sha256=hashlib.sha256(original).hexdigest(),
                  adapted_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                  folds=proofs, expansion=expansion_proofs, nodes=len(graph.operators),
                  full_model_numerical_pass=False, physical_fit=False)
    path.with_name("index-adapter.json").write_text(json.dumps(report, indent=2) + "\n")
    return report
