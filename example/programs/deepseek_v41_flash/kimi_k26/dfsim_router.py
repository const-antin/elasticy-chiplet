"""Strict physical router adapter; preserves runtime scores and weight reads.

Only replaces wide multihot selection/Shuffle with bounded exact candidates and
ascending runtime IDs. Original source graph and all tensor payloads are retained.
"""
import hashlib,json,subprocess,tempfile
from pathlib import Path
from evaluation_policy import BF16_VARIANT, assert_bf16_graph, variant_metadata
from kimi_k26.evaluation import record_input
import numpy as np
from proto_paths import compiler_schema, protoc_binary
from google.protobuf import descriptor_pb2,descriptor_pool,message_factory


def adapt_router(path,compiler_root=None, *, expected_width=384, expected_k=8, label='Kimi', evaluation_variant=None):
    path=Path(path);raw=path.read_bytes();schema=compiler_schema(compiler_root)
    with tempfile.TemporaryDirectory() as temp:
        descriptor=Path(temp)/'schema.pb'
        subprocess.run([protoc_binary(),f'--proto_path={schema}','--include_imports',f'--descriptor_set_out={descriptor}','graph.proto'],check=True)
        bundle=descriptor_pb2.FileDescriptorSet.FromString(descriptor.read_bytes())
    pool=descriptor_pool.DescriptorPool()
    for file in bundle.file:pool.Add(file)
    graph=message_factory.GetMessageClass(pool.FindMessageTypeByName('step_perf_ir.ProgramGraph')).FromString(raw)
    ops={n.id:n for n in graph.operators}
    original_random={n.id:n.SerializeToString() for n in graph.operators if n.WhichOneof('op_type')=='random_off_chip_load'}
    wide=[n for n in graph.operators if n.WhichOneof('op_type')=='unarymap' and n.unarymap.func.WhichOneof('elem_elem_fn')=='topk_multihot']
    assert len(wide)==1
    selector=wide[0];k=selector.unarymap.func.topk_multihot.k;width=selector.unarymap.func.topk_multihot.width
    assert (k,width)==(expected_k,expected_width),f'expected full {label}{expected_width}/top{expected_k}'
    shuffle,=[n for n in graph.operators if n.WhichOneof('op_type')=='shuffle' and n.shuffle.index_id==selector.id]
    ids,=[n for n in graph.operators if n.WhichOneof('op_type')=='unarymap' and n.unarymap.input_id==shuffle.id and n.unarymap.stream_idx==1]
    assert ids.unarymap.func.WhichOneof('elem_elem_fn')=='select_to_scalar'
    assert shuffle.shuffle.rank==1,'router adapter requires exactly one consumed score-stream axis'
    assert ops[selector.unarymap.input_id].out_stream_shape[-1].static==1,'consumed score-stream axis must be singleton'
    flattened,=[n for n in graph.operators if n.WhichOneof('op_type')=='flatten' and n.flatten.input_id==shuffle.id and n.flatten.stream_idx==0]
    source=selector.unarymap.input_id;source_port=selector.unarymap.stream_idx
    saved=shuffle.shuffle.input_id;saved_port=shuffle.shuffle.stream_idx if 'stream_idx' in shuffle.shuffle.DESCRIPTOR.fields_by_name else 0
    dtype=flattened.flatten.dtype.__class__();dtype.CopyFrom(flattened.flatten.dtype)
    next_id=max(ops)+1
    def new(name):
        nonlocal next_id
        op=graph.operators.add(id=next_id,name=name,parallel_factor=1);next_id+=1
        if selector.HasField('chiplet_placement'):op.chiplet_placement.CopyFrom(selector.chiplet_placement)
        op.group_id=selector.group_id
        return op
    replay=new(f'{label}CollapseShuffleSource');replay.flatten.input_id=saved;replay.flatten.stream_idx=saved_port;replay.flatten.min_rank=0;replay.flatten.max_rank=1;replay.flatten.dtype.CopyFrom(dtype)
    replay.out_stream_shape.extend(ops[saved].out_stream_shape[:-1])
    ids.ClearField('unarymap')
    ids.topk.input_id=source
    ids.topk.stream_idx=source_port
    ids.topk.k=k
    ids.topk.dtype_in.CopyFrom(selector.unarymap.dtype_a)
    ids.topk.dtype_out.u64.row_static=1
    ids.topk.dtype_out.u64.col_static=1
    flattened.ClearField('flatten');flattened.repeat_static.input_id=replay.id;flattened.repeat_static.stream_idx=0;flattened.repeat_static.repeat_factor=k;flattened.repeat_static.dtype.CopyFrom(dtype)
    kept=[n for n in graph.operators if n.id not in (shuffle.id, selector.id)];del graph.operators[:];graph.operators.extend(kept)
    assert original_random=={n.id:n.SerializeToString() for n in graph.operators if n.WhichOneof('op_type')=='random_off_chip_load'},'runtime weight/data readers must be unchanged'
    if evaluation_variant is not None:
        if evaluation_variant != BF16_VARIANT:
            raise ValueError(evaluation_variant)
        assert_bf16_graph(graph)
    path.with_suffix('.stage2.pb').write_bytes(raw);path.write_bytes(graph.SerializeToString())
    if evaluation_variant == BF16_VARIANT:
        record_input(path.parent)
    report=dict(source_sha256=hashlib.sha256(raw).hexdigest(),adapted_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),experts=width,k=k,id_source='runtime Counter',ordering='ascending selected global expert ID',selection='bounded exact reservoir',consumed_score_stream_rank=1,host_selected_ids=False,host_selected_weights=False,unchanged_random_reader_ids=sorted(original_random),physical_fit=False)
    if evaluation_variant == BF16_VARIANT:
        report.update(variant_metadata())
    path.with_suffix('.router-adapter.json').write_text(json.dumps(report,indent=2)+'\n')
    return report
