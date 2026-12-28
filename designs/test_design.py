"""Design file validation, partitioning and mesh-link tests.

Run: python3 -m pytest designs/test_design.py
"""
import json
from pathlib import Path

import pytest

import generate
from design import Design, DesignError

HERE = Path(__file__).resolve().parent


def mono():
    return Design.load(HERE / 'monolithic-n4-4x4.json')


def chiplet():
    return Design.load(HERE / 'chiplet-4x4-n1.json')


def test_default_design_is_the_hardware_fabric():
    """The whole point of non-chiplet mode: the composite IS the monolithic chip."""
    assert len(mono().grid) == 10 and len(mono().grid[0]) == 9
    assert mono().counts() == {'IO': 12, 'MMU': 16, 'PMU': 36, 'CU': 16, 'Rsv': 10}


def test_checked_in_designs_match_the_generator():
    """Hand-edited drift between the files and generate.py would be silent otherwise."""
    assert mono().to_json() == generate.build('non-chiplet', 1, 4, 4).to_json()
    assert chiplet().to_json() == generate.build('chiplet', 1, 4, 4).to_json()


def test_non_chiplet_removes_interior_io_and_blanks():
    """Against the tiled layout: far fewer IO units, and interior nodes are solid."""
    assert chiplet().counts()['IO'] == 48 and mono().counts()['IO'] == 12
    assert chiplet().counts()['Rsv'] == 48 and chiplet().counts()['COMM'] == 16 and mono().counts()['Rsv'] == 10
    interior = [n for n in mono().nodes() if 0 < n.cx and 0 < n.cy < mono().grid_y - 1]
    assert interior and all('Rsv' not in sum(map(list, n.tiles), []) for n in interior)
    assert all(n.counts()['IO'] == 0 for n in interior)


def test_chiplet_requires_hierarchical_comm_and_monolith_forbids_comm():
    """Non-COMM fabrics are monolithic-only (single or multi-DAM); chiplets always use COMM."""
    d_chip = generate.build('chiplet', 1, 2, 2)
    assert d_chip.is_hierarchical()
    assert d_chip.counts()['COMM'] == 4
    with pytest.raises(ValueError, match='COMM'):
        generate.build('chiplet', 1, 2, 2, hierarchical=False)
    d_mono = generate.build('non-chiplet', 1, 4, 4)
    assert not d_mono.is_hierarchical()
    assert d_mono.counts().get('COMM', 0) == 0
    with pytest.raises(ValueError, match='chiplet'):
        generate.build('non-chiplet', 1, 4, 4, hierarchical=True)
    bad = json.loads(d_chip.to_json())
    bad['grid'] = [['Rsv' if t == 'COMM' else t for t in row] for row in bad['grid']]
    bad['generator'].pop('hierarchical', None)
    with pytest.raises(DesignError, match='COMM'):
        Design(bad)


def test_node_classes():
    """Six shapes for a 4x4 cut; the chiplet layout keeps its single cached model."""
    assert len(mono().node_classes()) == 6
    assert len(chiplet().node_classes()) == 1
    assert sum(len(v) for v in mono().node_classes().values()) == 16


def test_units_are_conserved_by_the_partition():
    design = mono()
    totals = {}
    for node in design.nodes():
        for kind, count in node.counts().items():
            totals[kind] = totals.get(kind, 0) + count
    assert {k: v for k, v in totals.items() if v} == \
        {k: v for k, v in design.counts().items() if k != 'Rsv'}


def test_adjacent_nodes_present_equal_edges():
    """Ragged tiling only works because widths vary by column and heights by row."""
    nodes = {(n.cx, n.cy): n for n in mono().nodes()}
    for (cx, cy), node in nodes.items():
        right, below = nodes.get((cx + 1, cy)), nodes.get((cx, cy + 1))
        assert right is None or right.height == node.height
        assert below is None or below.width == node.width


@pytest.mark.parametrize('design', [mono(), chiplet()])
def test_links_are_paired_and_complete(design):
    links = design.links()
    assert len(set(links)) == len(links), 'duplicate directed link'
    forward = set(links)
    for src, src_lane, dst, dst_lane in links:
        assert (dst, dst_lane, src, src_lane) in forward, 'link is not bidirectional'
    # Every lane is used at most once per direction.
    assert len({(src, lane) for src, lane, _, _ in links}) == len(links)
    nodes = design.nodes()
    seams = sum(node.height for node in nodes if node.cx + 1 < design.grid_x) + \
        sum(node.width for node in nodes if node.cy + 1 < design.grid_y)
    spill = sum(design.spill_size(node)[1] for node in nodes if node.cx + 1 < design.grid_x) + \
        sum(design.spill_size(node)[0] for node in nodes if node.cy + 1 < design.grid_y)
    # Each seam port carries data and credit, and each spill port six planes,
    # in both directions.
    assert len(links) == 4 * seams + 12 * spill
    assert all(lane < design.node_lanes(nodes[a]) and other < design.node_lanes(nodes[b])
               for a, lane, b, other in links)


def test_spill_lanes_follow_the_mesh_lanes_and_pair_facing_ports():
    """Six planes per node after data and credit: NoC, then the BFS channels."""
    design = mono()
    nodes = design.nodes()
    assert [design.spill_size(n) for n in nodes] == [(3, 2)] * 12 + [(3, 3)] * 4
    assert design.node_lanes(nodes[0]) == nodes[0].lanes + 6 * 2 * (3 + 2) == 84
    links = set(design.links())
    for node in nodes:
        w, h = design.spill_size(node)
        index = node.cy * design.grid_x + node.cx
        for plane in range(6):
            base = node.lanes + plane * 2 * (w + h)
            if node.cx + 1 < design.grid_x:
                right = nodes[index + 1]
                obase = right.lanes + plane * 2 * sum(design.spill_size(right))
                for p in range(h):
                    assert (index, base + h + p, index + 1, obase + p) in links
            if node.cy + 1 < design.grid_y:
                below = nodes[index + design.grid_x]
                bw, bh = design.spill_size(below)
                obase = below.lanes + plane * 2 * (bw + bh)
                for p in range(w):
                    assert (index, base + 2 * h + w + p, index + design.grid_x, obase + 2 * bh + p) in links
            # Chip edges have lanes but no links.
            if node.cx == 0:
                assert not any(a == index and base <= lane < base + h for a, lane, _, _ in links)


def test_spill_origins_tile_the_chip_neighbor_grid():
    from neighbor_topology import topology
    design = mono()
    chip = topology(design)
    covered = {}
    for node in design.nodes():
        (ox, oy), (w, h) = design.spill_origin(node), design.spill_size(node)
        local = topology(design, node)
        assert {(ox + x, oy + y) for x, y in local.endpoints} <= set(chip.endpoints)
        for y in range(h):
            for x in range(w):
                assert (ox + x, oy + y) not in covered
                covered[(ox + x, oy + y)] = node
    assert set(covered) == {(x, y) for y in range(chip.height) for x in range(chip.width)}
    assert [design.spill_peers(n) for n in design.nodes()[:4]] == [0b1010, 0b1011, 0b1011, 0b1001]
    assert design.spill_peers(design.nodes()[-1]) == 0b0101


def test_chiplets_have_no_spill_lanes():
    design = chiplet()
    node = design.nodes()[5]
    assert design.spill_size(node) == (0, 0) and design.node_lanes(node) == node.lanes
    assert (design.spill_origin(node), design.spill_peers(node)) == ((0, 0), 0)


def test_links_join_the_facing_sides():
    """A right-edge lane must land on the neighbour's left edge, same row offset."""
    design = mono()
    nodes = {(n.cx, n.cy): n for n in design.nodes()}
    a, b = nodes[(0, 0)], nodes[(1, 0)]
    index_a, index_b = 0, 1
    for p in range(a.height):
        assert (index_a, a.height + p, index_b, p) in set(design.links())


def test_pmu_mesh_is_rectangular_and_contiguous_per_node():
    design = mono()
    assert design.pmu_mesh_size() == (4, 9)
    for node in design.nodes():
        coords = [design.pmu_grid_coord(u.abs_x, u.abs_y) for u in node.units('PMU')]
        xs, ys = {c[0] for c in coords}, {c[1] for c in coords}
        assert len(coords) == len(xs) * len(ys)
    # Bottom nodes own the extra PMU row that the monolithic chip has below its CUs.
    bottom = [n for n in design.nodes() if n.cy == design.grid_y - 1]
    assert all(n.counts()['PMU'] == 3 for n in bottom)


def test_grid_n_2_on_a_2x2_mesh_is_the_same_chip():
    """Same chip, coarser cut: capacity must not depend on how it was partitioned."""
    coarse = generate.build('non-chiplet', 2, 2, 2)
    assert coarse.grid == mono().grid
    assert coarse.col_widths == [5, 4] and coarse.row_heights == [5, 5]
    assert len(coarse.node_classes()) == 4


def test_generated_designs_round_trip():
    design = generate.build('non-chiplet', 1, 3, 2)
    assert Design(json.loads(design.to_json())).to_json() == design.to_json()
    assert design.fingerprint() == generate.build('non-chiplet', 1, 3, 2).fingerprint()
    assert design.fingerprint() != mono().fingerprint()


def test_class_key_ignores_absolute_position():
    """Position is applied at runtime by set_location, so it must not fork the build."""
    design = mono()
    interior = [n for n in design.nodes() if n.width == 2 and n.height == 2]
    assert len({n.class_key() for n in interior}) == 1
    assert len({(n.cx, n.cy) for n in interior}) == 6


@pytest.mark.parametrize('mutate, message', [
    (lambda d: d.update(partition={'col_widths': [3, 2, 2], 'row_heights': [3, 2, 2, 3]}),
     'col_widths sums to'),
    (lambda d: d.update(partition={'col_widths': [3, 2, 2, 2], 'row_heights': [0, 5, 2, 3]}),
     'row_heights must be positive'),
    (lambda d: d.update(mode='sometimes'), 'mode must be one of'),
    (lambda d: d['grid'][0].__setitem__(0, 'GPU'), 'unknown tile'),
    (lambda d: d['grid'].__setitem__(0, d['grid'][0][:-1]), 'expected'),
])
def test_invalid_designs_are_rejected(mutate, message):
    data = json.loads(mono().to_json())
    mutate(data)
    with pytest.raises(DesignError, match=message):
        Design(data)


def test_partition_that_splits_the_pmu_mesh_is_rejected():
    """A cut through a PMU row leaves a node owning a ragged slice of the mesh."""
    data = json.loads(mono().to_json())
    data['partition'] = {'col_widths': [4, 5], 'row_heights': [3, 2, 2, 3]}
    with pytest.raises(DesignError, match='non-rectangular block of the PMU neighbor mesh'):
        Design(data)


def test_oversized_fabric_is_rejected():
    with pytest.raises(DesignError, match='exceeds the 128x128'):
        generate.build('non-chiplet', 1, 80, 4)


# ---------------------------------------------------------------- BSV codegen

def grid_n_formulas(n):
    """The closed forms in ModernHeteroSystemImports.bsv, transcribed.

    A chiplet design must reproduce these exactly: it describes the same fabric
    the GRID_N path builds, so the two must be interchangeable.
    """
    io = [(2 * i + 1, 0) for i in range(n)] + [(0, 2 * i + 1) for i in range(n)] + \
         [(2 * i + 1, 2 * n + 1) for i in range(n)]
    mmu = [(2 * (i % n) + 1, 2 * (i // n) + 1) for i in range(n * n)]
    cu = [(2 * (i % n) + 2, 2 * (i // n) + 2) for i in range(n * n)]
    pmu = []
    for i in range(n * (2 * n + 1)):
        r, q = i % n, i // n
        pmu.append((2 * r + (2 if q % 2 == 0 else 1), q + 1))
    return {'IO': io, 'MMU': mmu, 'CU': cu, 'PMU': pmu}


@pytest.mark.parametrize('n', [1, 2, 3])
def test_chiplet_design_reproduces_the_grid_n_layout(n):
    import emit_bsv
    design = generate.build('chiplet', n, 2, 2)
    node = design.nodes()[0]
    expected = grid_n_formulas(n)
    for kind, coords in expected.items():
        actual = [(u.local_x, u.local_y) for u in node.units(kind)]
        if kind in ('IO', 'PMU'):
            # Unit index order is internal to a node, so compare as sets; PMU
            # order is pinned separately because the neighbour mesh depends on it.
            assert sorted(actual) == sorted(coords), kind
        else:
            assert actual == coords, kind
    assert (node.width, node.height) == (2 * n + 1, 2 * n + 2)
    # PMU indices must satisfy (i % NUM_PMUS_X, i / NUM_PMUS_X) == mesh coords.
    text = emit_bsv.emit(design, node)
    assert f'typedef {n} LAYOUT_NUM_PMUS_X;' in text
    assert f'typedef {2 * n + 1} LAYOUT_NUM_PMUS_Y;' in text
    assert [(u.local_x, u.local_y) for u in node.units('PMU')] == expected['PMU']


def test_emitted_layout_matches_the_node_it_describes():
    import emit_bsv
    design = mono()
    for key, nodes in design.node_classes().items():
        node = nodes[0]
        text = emit_bsv.emit(design, node)
        counts = node.counts()
        assert f'typedef {node.width} LAYOUT_IC_WIDTH;' in text
        assert f'typedef {node.height} LAYOUT_IC_HEIGHT;' in text
        for kind, name in (('IO', 'IO'), ('CU', 'CU'), ('MMU', 'MMU'), ('PMU', 'PMU')):
            assert f'typedef {counts[kind]} LAYOUT_NUM_{name};' in text
        assert 'import' not in text, 'NodeLayout must import nothing (Parameters imports it)'
        assert key in text
        # Hardware identity only: a class shared by two designs must emit the
        # same bytes, so that one cached model serves both.
        assert design.name not in text and design.fingerprint()[:16] not in text


def test_interior_node_layout_has_no_io_tables():
    import emit_bsv
    design = mono()
    interior = next(n for n in design.nodes() if n.counts()['IO'] == 0)
    text = emit_bsv.emit(design, interior)
    assert 'typedef 0 LAYOUT_NUM_IO;' in text
    assert 'function Integer layout_io_x(Integer i) = 0;' in text


def legacy_links(width, height, nx, ny):
    """The uniform mesh in runtime/src/fabric_mesh.rs, transcribed.

    A uniform design must produce exactly this table, or switching the default
    to the design-driven path would silently rewire existing chiplet runs.
    """
    lanes = 4 * (width + height)
    out = []
    for y in range(ny):
        for x in range(nx):
            a = y * nx + x
            for base in (0, lanes // 2):
                if x + 1 < nx:
                    for p in range(height):
                        out.append((a, base + height + p, a + 1, base + p))
                        out.append((a + 1, base + p, a, base + height + p))
                if y + 1 < ny:
                    for p in range(width):
                        out.append((a, base + 2 * height + width + p, a + nx,
                                    base + 2 * height + p))
                        out.append((a + nx, base + 2 * height + p, a,
                                    base + 2 * height + width + p))
    return out


@pytest.mark.parametrize('n,nx,ny', [(1, 4, 4), (1, 2, 3), (2, 2, 2), (3, 1, 4)])
def test_uniform_design_links_match_the_legacy_mesh(n, nx, ny):
    design = generate.build('chiplet', n, nx, ny)
    assert sorted(design.links()) == sorted(legacy_links(2 * n + 1, 2 * n + 2, nx, ny))


def test_ragged_design_links_are_not_the_uniform_table():
    """Sanity: the ragged case really does need per-node lane offsets."""
    design = mono()
    uniform = legacy_links(design.col_widths[0], design.row_heights[0],
                           design.grid_x, design.grid_y)
    assert sorted(design.links()) != sorted(uniform)


def test_node_plan_offsets_tile_the_chip_without_gaps():
    """Absolute placement must cover every tile exactly once."""
    design = mono()
    covered = set()
    for node in design.nodes():
        for ly in range(node.height):
            for lx in range(node.width):
                cell = (node.x0 + lx, node.y0 + ly)
                assert cell not in covered, f'{cell} covered twice'
                covered.add(cell)
    assert len(covered) == design.width * design.height


def test_same_class_in_different_designs_emits_identical_local_bytes():
    """Only the delimited chip-wide section may depend on the rest of the design."""
    import emit_bsv
    def local(text):
        head, rest = text.split(emit_bsv.CHIP_BEGIN)
        return head + rest.split(emit_bsv.CHIP_END)[1]
    small, large = generate.build('non-chiplet', 1, 2, 2), generate.build('non-chiplet', 1, 4, 4)
    shared = set(small.node_classes()) & set(large.node_classes())
    assert shared, 'expected the corner and edge classes to be shared'
    for key in shared:
        a = emit_bsv.emit(small, small.node_classes()[key][0])
        b = emit_bsv.emit(large, large.node_classes()[key][0])
        assert local(a) == local(b)
        assert a != b, 'the chip-wide grid differs, so the compiled PMU coordinates do too'


# ------------------------------------------------- program validator agreement

def validator_module(monkeypatch=None):
    """hardware/res/validate_program.py keeps its own fabric model."""
    import importlib.util
    path = HERE.parent / 'hardware/res/validate_program.py'
    spec = importlib.util.spec_from_file_location('validate_program', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.parametrize('n,nx,ny', [(1, 4, 4), (2, 2, 2), (1, 2, 3)])
def test_validator_design_model_matches_its_grid_n_model(n, nx, ny, tmp_path):
    """A chiplet design must validate programs exactly as the formulas do.

    The validator is a third copy of the fabric (after the BSV typedefs and
    hwsim's CgraFabric). Reading the design replaces that copy; this pins the
    replacement to the behaviour it replaces wherever both can describe the
    same fabric.
    """
    import os
    os.environ['BSC_DEFS'] = (f'-D CHIPLET_SYSTEM -D CHIPLET_GRID_X={nx} '
                              f'-D CHIPLET_GRID_Y={ny} -D CHIPLET_GRID_N={n}')
    validate = validator_module()
    formulas = {
        'IO': validate.expand_multichip(validate.gen_io_coords(n), n),
        'PMU': validate.expand_multichip(validate.gen_pmu_coords(n), n),
        'MMU': validate.expand_multichip(validate.gen_mmu_coords(n), n),
        'CU': validate.expand_multichip(validate.gen_cu_coords(n), n),
    }
    path = tmp_path / 'chiplet.json'
    path.write_text(generate.build('chiplet', n, nx, ny).to_json())
    from_design = validate.design_tile_coords(path)
    assert {k: v for k, v in from_design.items() if k in formulas and v} == \
        {k: v for k, v in formulas.items() if v}
    assert len(from_design.get('COMM', ())) == nx * ny


def test_validator_sees_the_one_chip_fabric_not_a_replicated_tile():
    """The bug this guards: the encoder rejected a valid one-chip placement."""
    validate = validator_module()
    from_design = validate.design_tile_coords(HERE / 'monolithic-n4-4x4.json')
    assert len(from_design['IO']) == 12 and len(from_design['PMU']) == 36
    # (5,5) is an MMU on the real chip but a PMU in the replicated 4x4 tiling,
    # and (3,0) is an IO on the chip but a blank router in the tiling.
    assert (5, 5) in from_design['MMU'] and (5, 5) not in from_design['PMU']
    assert (3, 0) in from_design['IO']


# --------------------------------------------------------------- cache L2 node
# The cache backend needs one chip-wide L2 in a node of its own. These assert
# the properties the driver relies on: fabric node indices unchanged, cache
# lanes clear of every mesh lane, and one request/response pair per node.

def test_l2_node_sits_after_every_fabric_node():
    d = Design.load(HERE / 'monolithic-n4-4x4.json')
    assert d.l2_node_index() == len(d.nodes())
    # Seams sit above the eight nominal mesh lanes the bridge reserves for the
    # L2's 1x1 geometry, so the total includes that base.
    assert d.l2_node_lanes() == d.l2_cache_lane_base() + 2 * len(d.nodes())


def test_cache_lanes_never_collide_with_mesh_lanes():
    # Design.links() only ever indexes below `lanes`, so appending there is what
    # keeps the two kinds of traffic apart whatever shape the partition is.
    for name in ('monolithic-n4-4x4.json', 'chiplet-4x4-n1.json'):
        d = Design.load(HERE / name)
        mesh = {(src, lane) for src, lane, _, _ in d.links()}
        mesh |= {(dst, lane) for _, _, dst, lane in d.links()}
        cache = {(src, lane) for src, lane, _, _ in d.cache_links()}
        cache |= {(dst, lane) for _, _, dst, lane in d.cache_links()}
        fabric = set(range(len(d.nodes())))
        collisions = {(n, l) for (n, l) in cache & mesh if n in fabric}
        assert not collisions, f'{name}: cache lanes overlap mesh lanes {collisions}'


def test_l2_seam_lanes_clear_the_nominal_mesh_lanes():
    # The L2 node reports a 1x1 geometry, so lanes 0..7 belong to a mesh it has
    # no links on. A seam landing there would be a lane the node ignores.
    d = Design.load(HERE / 'monolithic-n4-4x4.json')
    l2 = d.l2_node_index()
    for src, lane, dst, dlane in d.cache_links():
        if src == l2:
            assert lane >= d.l2_cache_lane_base(), (src, lane)
        if dst == l2:
            assert dlane >= d.l2_cache_lane_base(), (dst, dlane)


def test_every_fabric_node_gets_one_request_and_one_response():
    d = Design.load(HERE / 'monolithic-n4-4x4.json')
    l2 = d.l2_node_index()
    for index, node in enumerate(d.nodes()):
        out = [l for s, l, dst, _ in d.cache_links() if s == index and dst == l2]
        back = [l for s, _, dst, l in d.cache_links() if s == l2 and dst == index]
        assert out == [d.cache_lane_base(node)], index
        assert back == [d.cache_lane_base(node) + 1], index


def test_cache_links_are_absent_until_asked_for():
    # The PMU path must be untouched: adding the cache backend may not change
    # what a design reports by default, or every cached PMU model is invalidated.
    d = Design.load(HERE / 'monolithic-n4-4x4.json')
    assert all(src < d.l2_node_index() and dst < d.l2_node_index()
               for src, _, dst, _ in d.links())


def test_eight_by_eight_chiplets_with_larger_local_grid():
    d = generate.build('chiplet', 4, 8, 8)
    assert (d.width, d.height) == (72, 80)
    assert len(list(d.nodes())) == 64
