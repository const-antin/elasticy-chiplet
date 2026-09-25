from dataclasses import replace
from config import Config
from layer import build, make_inputs


def test_attention_to_mlp_cut_is_only_residual_activation():
    c = replace(Config.small(), batch_size=2, block_length=3)
    p, draft, context = make_inputs(c)
    graph = build(c, p, draft, context)
    assert graph.graph.get('phases') == {1: 'attention', 2: 'mlp'}
    from phase_support import phase_report
    report = phase_report(graph)
    assert report['max_live_bytes'] == 2 * 3 * c.hidden_size * 4
    assert len(report['crossings']) == 2
    assert all(x['producer_type'] == 'Bufferize' for x in report['crossings'])


def test_all_gemms_use_explicit_transposed_rhs():
    from probe import mf
    c = Config.small()
    graph = build(c, *make_inputs(c))
    gemms = [n for n in graph if isinstance(getattr(n, 'fn', None), mf.Matmul)]
    assert gemms
    assert all(n.fn.weight_transposed for n in gemms)
