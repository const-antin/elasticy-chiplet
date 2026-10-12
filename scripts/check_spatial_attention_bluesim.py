#!/usr/bin/env python3
"""Audit full-layer completion plus native spatial-attention stream counts.

This is control/transport evidence. Tensor values are checked separately by the
serialized STeP/eager tests; configured KV bytes are not measured HBM traffic.
"""
import argparse
import json
from pathlib import Path

from check_gpt_oss_bluesim import check as check_layer, require
from spatial_attention_progress import observe


def check_attention_streams(schedule, communication):
    engines={e['rank']:e for e in schedule['engines']}
    query_edges=communication['query_edges']
    require(len(query_edges)==len(engines), 'missing or duplicate query delivery edges')
    seen=set()
    for edge in query_edges:
        rank=edge['destination_rank']
        require(rank in engines and rank not in seen, 'missing or duplicate query destination')
        seen.add(rank)
        engine=engines[rank]
        heads=engine['query_head_range'][1]-engine['query_head_range'][0]
        # The full GPT-OSS program uses [1,64] query/output tiles, lowered to
        # four physical 16x16 data tiles (with unused rows), per query head.
        require(edge['data_tile_deliveries']==heads*4 and edge['end_deliveries']==1,
                f'query stream for rank {rank} did not deliver every head exactly once')
    expected={(r['source'],r['destination'],r['merge_level']):r
              for r in schedule['global_routes']}
    actual=communication['reduction_edges']
    require(len(actual)==len(expected), 'missing or duplicate reduction edges')
    seen=set()
    for edge in actual:
        key=edge['source'],edge['destination'],edge['level']
        require(key in expected and key not in seen, 'unexpected or duplicate reduction edge')
        seen.add(key)
        engine=engines[edge['source']]
        heads=engine['query_head_range'][1]-engine['query_head_range'][0]
        # Current lowering sends m to max and subtraction separately, plus
        # one l and one O stream. Thus three scalar streams and one vector.
        # A future lowering that coalesces these broadcasts needs a new audit.
        ports=edge['input_ports']
        require(len(ports)==4 and len({p['key'] for p in ports})==4,
                'unsupported reduction lowering; expected four distinct native inputs')
        require(sorted(p['data'] for p in ports)==[heads,heads,heads,heads*4]
                and all(p['ends']==1 and p['other']==0 for p in ports),
                f'incomplete or duplicated partial states on reduction {key}')
    return dict(query_edges=len(query_edges),reduction_edges=len(actual),
                query_data_tiles=sum(e['data_tile_deliveries'] for e in query_edges),
                reduction_data_tiles=sum(sum(p['data'] for p in e['input_ports']) for e in actual),
                reduction_end_markers=sum(sum(p['ends'] for p in e['input_ports']) for e in actual))


def check(out, run):
    layer=check_layer(out,run)
    manifest=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    require(manifest['config']['head_dim']==64,'stream accounting requires GPT-OSS head_dim=64')
    schedule=manifest['flashdecode']
    activity=observe(out,run)
    require(not activity['errors'],'hardware errors in attention activity logs')
    streams=check_attention_streams(schedule,activity['communication'])
    return dict(passed=True,scope='Full-layer and spatial-attention control/transport completion; numerical correctness is separate',
                layer=layer,attention_streams=streams,phase_activity=activity['phases'],
                communication=activity['communication'],
                planned_external_kv=dict(useful_bytes=schedule['useful_kv_bytes'],padding_bytes=schedule['padding_kv_bytes']),
                logical_global_state_payload_elements=schedule['global_merge_payload_elements'])


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--run',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    try: result=check(args.out,args.run)
    except (ValueError,OSError,KeyError) as exc:
        args.output.write_text(json.dumps(dict(passed=False,error=str(exc)),indent=2)+'\n')
        raise SystemExit(str(exc))
    args.output.write_text(json.dumps(result,indent=2)+'\n')
    print('PASS:',result['attention_streams'])
