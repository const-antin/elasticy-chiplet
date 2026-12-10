import hashlib
import json
from pathlib import Path
import sys
import pytest

sys.path.insert(0,str(Path(__file__).resolve().parents[1] / "scripts"))
from parallel_kernel_contract import compiler_environment, verify_fifo_report


def fixture(tmp_path):
    pb=tmp_path/'gpt.pb';pb.write_bytes(b'graph')
    ids=tmp_path/'required-fifo-readers.json';ids.write_text('[1,2,3]')
    contract=dict(parallelism=dict(io_capacity_tiles=1024,grid=[4,4]),io=dict(capacity_tiles=1024),
        source_pb_sha256=hashlib.sha256(pb.read_bytes()).hexdigest(),
        required_readers_sha256=hashlib.sha256(ids.read_bytes()).hexdigest())
    (tmp_path/'parallel-kernel-contract.json').write_text(json.dumps(contract))
    return pb,ids


def test_contract_preserves_all_required_readers_across_process_boundary(tmp_path):
    pb,ids=fixture(tmp_path)
    env=compiler_environment(pb)
    assert env['HWSIM_IO_PREFETCH_REQUIRED_TILES']=='1024'
    assert env['HWSIM_IO_PREFETCH_TILES']=='1024'
    assert Path(env['HWSIM_IO_PREFETCH_REQUIRED_READERS'])==ids
    assert env['HWSIM_CHIPLET_GRID_X']=='4'


@pytest.mark.parametrize('file',['graph','readers'])
def test_stale_contract_is_fatal(tmp_path,file):
    pb,ids=fixture(tmp_path)
    (pb if file=='graph' else ids).write_bytes(b'changed')
    with pytest.raises(ValueError,match='Stale'):compiler_environment(pb)


def test_incompatible_capacity_or_grid_is_fatal(tmp_path):
    pb,_=fixture(tmp_path)
    for key,value in [('HWSIM_IO_PREFETCH_REQUIRED_TILES','512'),('HWSIM_IO_PREFETCH_TILES','512'),('HWSIM_CHIPLET_GRID_X','8')]:
        with pytest.raises(ValueError,match='conflicts'):compiler_environment(pb,{key:value})


def test_legacy_programs_unchanged(tmp_path):
    assert compiler_environment(tmp_path/'legacy.pb')=={}


@pytest.mark.parametrize('broken',['missing','replay','capacity','none'])
def test_actual_compiler_fifo_coverage(tmp_path,broken):
    pb,_=fixture(tmp_path)
    report=[dict(file_path_id=i,required=True,bounded_fifo=True,internal_identity_replay=False,
        prefetch_tiles=1024,encoded_storage_limit=0x80000400,backend='regular PMU') for i in (1,2,3)]
    if broken=='missing':report.pop()
    if broken=='replay':report[0]['internal_identity_replay']=True
    if broken=='capacity':report[0]['prefetch_tiles']=512
    path=tmp_path/'io-prefetch.json';path.write_text(json.dumps(report))
    if broken=='none':verify_fifo_report(pb,path)
    else:
        with pytest.raises(ValueError):verify_fifo_report(pb,path)


def test_program_compile_persists_contract(tmp_path,monkeypatch):
    # Exercise the real compile subprocess boundary hook without rendering DOT.
    root=Path(__file__).resolve().parents[1]
    sys.path.insert(0,str(root/'example'))
    import build_and_simulate
    build_and_simulate._ensure_step_tl_paths()
    import programs.gpt_oss_parallel as program
    from end_to_end.gpt_oss import GPTOSSConfig
    from step_py.kernels.phase_parallel import LayerParallelism,ProjectionPlan,AttentionPlan
    from dataclasses import asdict
    import utils.draw_graph as drawing
    config=GPTOSSConfig(hidden_size=32,intermediate_size=32,num_attention_heads=4,
        num_key_value_heads=2,head_dim=8,num_experts=8,experts_per_token=4)
    plan=LayerParallelism((2,2),0,*([ProjectionPlan(2)]*3),AttentionPlan(2,1,1,2,1,1,2),
        ProjectionPlan(4),ProjectionPlan(2,2),*([ProjectionPlan(4)]*3),tile=2)
    path=tmp_path/'plan.json';path.write_text(json.dumps(asdict(plan)))
    monkeypatch.setenv('GPT_OSS_PARALLEL_PLAN',str(path));monkeypatch.setenv('GPT_OSS_CONTEXT','6')
    monkeypatch.setattr(program,'GPTOSSConfig',lambda:config)
    monkeypatch.setattr(drawing,'save_graph_format',lambda *a,**k:None)
    pb=build_and_simulate.compile_program('gpt_oss_parallel',tmp_path/'output',42)
    env=compiler_environment(pb)
    assert env['HWSIM_IO_PREFETCH_REQUIRED_TILES']=='1024'
    assert env['HWSIM_IO_PREFETCH_TILES']=='1024'
    assert env['HWSIM_CHIPLET_GRID_X']=='2'
    assert len(json.loads(Path(env['HWSIM_IO_PREFETCH_REQUIRED_READERS']).read_text()))>40
