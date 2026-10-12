"""Reject incomplete intermediate attention streams despite final outputs."""
import copy
from pathlib import Path
import sys
import pytest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
from check_spatial_attention_bluesim import check_attention_streams


def fixture():
    schedule=dict(engines=[dict(rank=r,query_head_range=[0,8]) for r in range(2)],
                  global_routes=[dict(source=1,destination=0,merge_level=0)])
    communication=dict(query_edges=[dict(destination_rank=r,data_tile_deliveries=32,end_deliveries=1)
                                    for r in range(2)],
                       reduction_edges=[dict(source=1,destination=0,level=0,input_ports=[
                           dict(key=f'input{i}',data=n,ends=1,other=0) for i,n in enumerate((8,8,8,32))])])
    return schedule,communication


def test_complete_attention_streams():
    result=check_attention_streams(*fixture())
    assert result==dict(query_edges=2,reduction_edges=1,query_data_tiles=64,
                        reduction_data_tiles=56,reduction_end_markers=4)


@pytest.mark.parametrize('fault',['missing_query','duplicate_query','query_tile','query_end',
                                 'missing_merge','duplicate_merge','wrong_edge','missing_port',
                                 'duplicate_port','state_tile','state_end','unexpected_scalar'])
def test_incomplete_attention_streams_rejected(fault):
    schedule,comm=fixture();q=comm['query_edges'];m=comm['reduction_edges'];ports=m[0]['input_ports']
    if fault=='missing_query':q.pop()
    elif fault=='duplicate_query':q[1]['destination_rank']=0
    elif fault=='query_tile':q[0]['data_tile_deliveries']-=1
    elif fault=='query_end':q[0]['end_deliveries']=0
    elif fault=='missing_merge':m.pop()
    elif fault=='duplicate_merge':m.append(copy.deepcopy(m[0]))
    elif fault=='wrong_edge':m[0]['destination']=1
    elif fault=='missing_port':ports.pop()
    elif fault=='duplicate_port':ports[1]['key']=ports[0]['key']
    elif fault=='state_tile':ports[0]['data']+=1
    elif fault=='state_end':ports[0]['ends']=0
    elif fault=='unexpected_scalar':ports[0]['other']=1
    with pytest.raises(ValueError):check_attention_streams(schedule,comm)


@pytest.mark.parametrize('counts,ends',[
    ([0,0,0,0],[0,0,0,0]),
    ([4,0,0,0],[0,0,0,0]),
    ([8,8,5,17],[1,1,0,0]),
    ([32,8,8,8],[1,1,1,1]),
])
def test_valid_incomplete_stream_prefixes(counts,ends):
    from spatial_attention_progress import attention_prefix_errors
    schedule,comm=fixture()
    for p,n,end in zip(comm['reduction_edges'][0]['input_ports'],counts,ends):
        p.update(data=n,ends=end)
    assert not attention_prefix_errors(schedule,comm)


@pytest.mark.parametrize('counts,ends',[
    ([8,8,11,39],[1,1,0,0]),  # observed original native overproduction
    ([8,8,128,512],[1,1,1,1]),  # full 16-step trajectories escaped TakeLast
    ([8,8,9,9],[1,1,0,0]),  # two streams cannot both occupy the vector slot
    ([8,8,8,31],[1,1,1,1]),  # closed short vector
    ([8,8,8,32],[1,1,1,2]),
])
def test_impossible_stream_prefixes_rejected(counts,ends):
    from spatial_attention_progress import attention_prefix_errors
    schedule,comm=fixture()
    for p,n,end in zip(comm['reduction_edges'][0]['input_ports'],counts,ends):
        p.update(data=n,ends=end)
    assert len(attention_prefix_errors(schedule,comm))==1
