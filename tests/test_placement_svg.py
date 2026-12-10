import json
import sys
import shutil
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from placement_svg import render_directory


def test_svg_preserves_phase_positions_and_chiplet_boundaries(tmp_path):
    def fixture(row):
        return {'rows': 2, 'cols': 2,
                'chiplets': {'grid_x': 2, 'grid_y': 1, 'local_height': 2, 'local_width': 1},
                'tiles': [{'row': r, 'col': c, 'type': 'MMU'} for r in range(2) for c in range(2)],
                'initial': {'cost': 10, 'groups': [{'id': 0, 'row': 0, 'col': 0, 'owner': {'domain': 0, 'shard': 0}}]},
                'final': {'cost': 5, 'groups': [{'id': 0, 'row': row, 'col': 1, 'owner': {'domain': 0, 'shard': 0}}]},
                'connections': []}
    for name, row in [('color_10', 1), ('color_2', 0)]:
        (tmp_path / f'graph_phase_{name}_placement.json').write_text(json.dumps(fixture(row)))
    viewer = render_directory(tmp_path)
    svg = tmp_path / 'placement.svg'
    doc = ET.parse(svg).getroot()
    ns = {'s': 'http://www.w3.org/2000/svg'}
    layers = [g for g in doc.findall('s:g', ns) if g.get('id', '').startswith('phase-')]
    assert len(layers) == 4
    assert [g.get('id') for g in layers if g.get('style') == 'display:inline'] == ['phase-0-final']
    assert 'color_2' in ''.join(layers[1].itertext())
    assert 'color_10' in ''.join(layers[3].itertext())
    for layer in layers:
        bounds = [r for r in layer.findall('s:rect', ns) if r.get('class') == 'boundary']
        assert len(bounds) == 2
        assert bounds[0].get('x') == '35'
        assert bounds[1].get('x') == '285'
        assert bounds[0].get('height') == '240'
    assert doc.find('s:script', ns) is not None
    assert viewer == tmp_path / 'placement.html'
    assert '<svg ' in viewer.read_text()
    assert '<script>' in viewer.read_text()
    assert 'Download SVG' in viewer.read_text()
    # Execution order comes from the compiler, not alphabetical phase names.
    (tmp_path / 'placement_phases.json').write_text(json.dumps([
        'graph_phase_color_10_placement.json', 'graph_phase_color_2_placement.json']))
    render_directory(tmp_path)
    doc = ET.parse(svg).getroot()
    first = doc.find("s:g[@id='phase-0-final']", ns)
    assert 'color_10' in ''.join(first.itertext())
    if shutil.which('node'):
        # Execute the actual embedded controls against their SVG layer interface.
        script = doc.find('s:script', ns).text
        harness = '''
const assert = require('node:assert/strict');
const layers = Object.fromEntries(['phase-0-initial','phase-0-final',
    'phase-1-initial','phase-1-final'].map(id=>[id,{style:{}}]));
let keyHandler;
global.document = {querySelectorAll:()=>Object.values(layers),
    getElementById:id=>layers[id],addEventListener:(name,fn)=>{keyHandler=fn;}};
'''
        checks = '''
show(); assert.equal(layers['phase-0-final'].style.display,'inline');
step(1); assert.equal(layers['phase-1-final'].style.display,'inline');
assert.equal(layers['phase-0-final'].style.display,'none');
toggle(); assert.equal(layers['phase-1-initial'].style.display,'inline');
keyHandler({key:'ArrowRight'}); assert.equal(layers['phase-0-initial'].style.display,'inline');
keyHandler({key:'f'}); assert.equal(layers['phase-0-final'].style.display,'inline');
'''
        subprocess.run(['node', '-e', harness + script + checks], check=True)


def test_no_placement_data(tmp_path):
    assert render_directory(tmp_path) is None


def test_hardware_sid_and_contents_follow_global_group_identity(tmp_path):
    from placement_svg import annotate_groups, group_lines
    packed = tmp_path / 'PackedConfigs.bsv'
    packed.write_text('''Foo config_42 = Foo {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig {}),
    cu1: tagged Valid (tagged Tag_ALU ALUConfig {opc: ADD}),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vec(StreamID{ id:9 }),
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) }
};
Foo config_43 = Foo {
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) }
};
''')
    data = {'initial': {'groups': [{'id': 0, 'global_id': 42, 'row': 0, 'col': 0}]},
            'final': {'groups': [{'id': 0, 'global_id': 42, 'row': 2, 'col': 1}]}}
    annotate_groups([('phase', data)], packed)
    for state in ('initial', 'final'):
        group = data[state]['groups'][0]
        assert group['sid'] == 3
        assert group['contents'] == ['mu1: Flatten', 'cu1: ALU (ADD)']
        assert 'g42 · sid: 3' in group_lines(group, state)[0]
    assert '(final)' in group_lines(data['initial']['groups'][0], 'initial')[0]
