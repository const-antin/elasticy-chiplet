"""Topology invariants; executable without third-party dependencies."""
import unittest
from collections import deque
from design import Design, DesignError
from generate import build
from neighbor_topology import topology
from emit_bsv import emit


class NeighborTopologyTests(unittest.TestCase):
    def test_global_geometry_and_capacity(self):
        design = build('non-chiplet', 1, 4, 4)
        grid = topology(design)
        self.assertEqual((grid.width, grid.height), (12,9))
        self.assertEqual((len(grid.standalone),len(grid.embedded)), (36,48))
        self.assertEqual(len(grid.io), 11)
        self.assertEqual(len(set(grid.endpoints)), 84 + len(grid.io))
        self.assertEqual(sum(i >= 0 for i in grid.slots), 84 + len(grid.io))
        self.assertEqual(sum(i < 0 for i in grid.slots), grid.width * grid.height - len(grid.endpoints))
        self.assertEqual(design.counts()['PMU'],36)
        # Occupied endpoints alone connect through the standalone backbones.
        occupied = set(grid.endpoints)
        seen, queue = set(), deque([grid.endpoints[0]])
        while queue:
            point = queue.popleft()
            if point in seen: continue
            seen.add(point)
            x,y = point
            queue.extend(p for p in ((x+1,y),(x-1,y),(x,y+1),(x,y-1))
                         if p in occupied and p not in seen)
        self.assertEqual(seen,occupied)

    def test_local_tables_and_distance(self):
        for design in (build('non-chiplet',1,4,4),build('non-chiplet',2,2,2),build('chiplet',2,2,2)):
            for node in design.nodes():
                grid=topology(design,node)
                self.assertEqual(len(grid.endpoints),len(node.units('PMU'))+3*len(node.units('MMU'))+len(grid.io))
                holes = grid.width * grid.height - len(grid.standalone) - len(grid.embedded)
                self.assertEqual(len(grid.io), min(len(node.units('IO')), holes))
                if design.mode == 'chiplet' or design.grid_x < 4:
                    self.assertEqual(len(grid.io), len(node.units('IO')))
                occupied=set(grid.endpoints)
                for i,(x,y) in enumerate(grid.endpoints):
                    self.assertEqual(grid.slots[y*grid.width+x],i)
                    expected=sum(1<<b for b,(dx,dy) in enumerate(((0,1),(0,-1),(-1,0),(1,0))) if (x+dx,y+dy) in occupied)
                    self.assertEqual(grid.flags[i],expected)
                # Each MMU's cell is  A B P0 / C P1 .
                for i in range(0,len(grid.embedded),3):
                    a,b,c=grid.embedded[i:i+3]
                    own=(a[0]+2,a[1])
                    self.assertIn(own,grid.standalone)
                    self.assertEqual(b,(a[0]+1,a[1]))
                    self.assertEqual(c,(a[0],a[1]+1))
                text=emit(design,node)
                self.assertIn(f'typedef {grid.width} LAYOUT_NEIGHBOR_WIDTH;',text)
                self.assertIn('layout_neighbor_flags',text)

    def test_node_class_bytes_independent_of_position(self):
        design=build('non-chiplet',1,4,4)
        for nodes in design.node_classes().values():
            self.assertEqual(len({emit(design,node) for node in nodes}),1)

    def test_missing_east_pmu_rejected(self):
        with self.assertRaisesRegex(DesignError,'east PMU'):
            Design({'grid':[['PMU','MMU']], 'partition':{'col_widths':[2],'row_heights':[1]}})
        with self.assertRaisesRegex(DesignError,'same DAM node'):
            Design({'grid':[['PMU','MMU','PMU']], 'partition':{'col_widths':[2,1],'row_heights':[1]}})

    def test_monolithic_bsv_math_matches_dense_tables(self):
        # Independently transcribe spill_x/y and CachePMU.myStream's GRID_N
        # formulas. Sparse coordinate slots must never become VPN identities.
        for n in (1, 2, 3, 4):
            design = build('chiplet', n, 1, 1)
            grid = topology(design, design.nodes()[0])
            pmus = n*(2*n+1)
            endpoints = pmus+3*n*n+3*n
            self.assertLessEqual(endpoints,128)
            self.assertEqual(3*n+pmus+n*n, 2*n*n+4*n+n*n)
            self.assertLessEqual(3*n+pmus+n*n,64)
            for e in range(endpoints):
                if e < pmus:
                    x,y = e%n,e//n
                    x,y = 3*x+(2 if y%2 == 0 and y < 2*n else 1),y
                elif e >= pmus+3*n*n:
                    i = e-pmus-3*n*n
                    x = 3*i if i < n else 2 if i < 2*n else 3*(i-2*n)+2
                    y = 2*(i-n)+1 if n <= i < 2*n else 2*n
                else:
                    m,b = divmod(e-pmus,3)
                    x,y = 3*(m%n)+(1 if b == 1 else 0),2*(m//n)+(1 if b == 2 else 0)
                self.assertEqual(grid.endpoints[e],(x,y))
                c,k = divmod(x,3)
                mmu_row = y%2 == 0 and y < 2*n
                if (mmu_row and k == 2) or (not mmu_row and k == 1):
                    dense = y*n+c
                elif mmu_row:
                    dense = pmus+3*((y//2)*n+c)+k
                elif y%2 == 1 and k == 0:
                    dense = pmus+3*((y//2)*n+c)+2
                else:
                    dense = -1
                if y == 2*n and k == 0: dense = pmus+3*n*n+c
                elif y == 2*n and k == 2: dense = pmus+3*n*n+2*n+c
                elif y%2 == 1 and x == 2: dense = pmus+3*n*n+n+y//2
                self.assertEqual(dense,e)
                self.assertEqual(grid.slots[y*grid.width+x],e)
            # Slot table is never indexed as a dense endpoint vector.
            self.assertTrue(all(e == -1 or 0 <= e < endpoints for e in grid.slots))

    def test_local_external_credit_envelope(self):
        design = build('non-chiplet',1,4,4)
        for node in design.nodes():
            counts = node.counts()
            clients = counts['IO']+counts['PMU']+counts['MMU']
            self.assertLessEqual(clients,8)
            grid = topology(design,node)
            self.assertLessEqual(len(grid.endpoints),128)

    def test_every_local_control_route_is_shortest_and_occupied(self):
        for design in (build('non-chiplet',1,4,4), build('non-chiplet',2,2,2), build('chiplet',4,1,1)):
            for node in design.nodes():
                grid=topology(design,node)
                routes=grid.routes
                index={xy:i for i,xy in enumerate(grid.endpoints)}
                for target in grid.endpoints:
                    distance={target:0}; queue=deque([target])
                    while queue:
                        x,y=queue.popleft()
                        for q in ((x,y+1),(x,y-1),(x-1,y),(x+1,y)):
                            if q in index and q not in distance:
                                distance[q]=distance[x,y]+1; queue.append(q)
                    for source in grid.endpoints:
                        point=source
                        for step in range(len(index)):
                            direction=routes[index[point]*len(index)+index[target]]
                            if point == target:
                                self.assertEqual(direction,-1)
                                self.assertEqual(step,distance[source])
                                break
                            self.assertIn(direction,range(4))
                            dx,dy=((0,1),(0,-1),(-1,0),(1,0))[direction]
                            point=(point[0]+dx,point[1]+dy)
                            self.assertIn(point,index)
                        else: self.fail(f'route did not terminate: {source}->{target}')

    def test_regular_bsv_control_route_reaches_every_endpoint(self):
        def direction(fx,fy,tx,ty,n):
            # PMUTypes.bsv regular-layout branch, independent of generated BFS.
            def occupied(x,y):
                return (y%2 == 0 and y < 2*n) or (y%2 == 1 and x%3 != 2) or (y == 2*n and x%3 == 1)
            if (fx,fy) == (tx,ty): return -1
            if not occupied(fx,fy): return 3 if fx%3 == 0 else 2
            if not occupied(tx,ty):
                parent = tx+1 if tx%3 == 0 else tx-1
                if (fx,fy) == (parent,ty): return 3 if tx>fx else 2
                tx = parent
            if occupied(fx,fy) and occupied(tx,ty):
                if fx//3 != tx//3:
                    if fy%2 == 0 and fy < 2*n: return 3 if tx>fx else 2
                    elif ty>fy and fy+1 < 2*n: return 0
                    else: return 1
                k=fx%3
                if fy != ty and not (k == 1 or (k == 0 and ty < 2*n)):
                    return 3 if k == 0 else 2
            if ty>fy: return 0
            if ty<fy: return 1
            if tx>fx: return 3
            if tx<fx: return 2
            return -1
        for n in (1,2,3,4):
            d=build('chiplet',n,1,1); grid=topology(d,d.nodes()[0])
            occupied=set(grid.endpoints)
            for source in occupied:
                for target in occupied:
                    point=source; seen=set()
                    while point!=target:
                        self.assertNotIn(point,seen,(n,source,target))
                        seen.add(point)
                        route=direction(*point,*target,n)
                        self.assertIn(route,range(4))
                        dx,dy=((0,1),(0,-1),(-1,0),(1,0))[route]
                        point=(point[0]+dx,point[1]+dy)
                        self.assertIn(point,occupied,(n,source,target))
                    self.assertEqual(direction(*point,*target,n),-1)
        self.assertEqual(direction(0,0,0,1,4),0) # legacy two-PMU test

    def test_physical_pmu_mmu_neighbours_are_mesh_neighbours(self):
        # Router-grid PMU/MMU adjacency is kept: a PMU touches one of the
        # buffers of every MMU next to it, inside a node and across seams.
        for design in (build('non-chiplet',1,4,4), build('chiplet',4,1,1)):
            grid = topology(design)
            pmus = sorted((u for n in design.nodes() for u in n.units('PMU')), key=lambda u: (u.abs_y, u.abs_x))
            mmus = sorted((u for n in design.nodes() for u in n.units('MMU')), key=lambda u: (u.abs_y, u.abs_x))
            spill = dict(zip(((u.abs_x,u.abs_y) for u in pmus), grid.standalone))
            buffers = {(u.abs_x,u.abs_y): grid.embedded[3*i:3*i+3] for i,u in enumerate(mmus)}
            links = 0
            for (px,py),(sx,sy) in spill.items():
                for mmu in ((px-1,py),(px+1,py),(px,py-1),(px,py+1)):
                    if mmu in buffers:
                        self.assertTrue(any(abs(sx-bx)+abs(sy-by) == 1 for bx,by in buffers[mmu]),
                                        (design.name, (px,py), mmu))
                        links += 1
            self.assertGreater(links, 0)

    def test_cross_flags_mark_seam_neighbours_only(self):
        from neighbor_topology import cross_flags
        design=build('non-chiplet',1,4,4)
        N,S,W,E=1,2,4,8
        for key,nodes in design.node_classes().items():
            node=nodes[0]
            grid=topology(design,node)
            flags=dict(zip(grid.endpoints,cross_flags(design,node)))
            # Holes are never endpoints, so they can never be flagged.
            self.assertEqual(len(flags),len(grid.endpoints))
            right=any(n.cx+1 < design.grid_x for n in nodes)
            bottom=any(n.cy+1 < design.grid_y for n in nodes)
            left=node.cx > 0; top=node.cy > 0
            # P0 meets the east node's A; C and P1 meet A and B below.
            self.assertEqual(flags[(2,0)] & E, E if right else 0)
            self.assertEqual(flags[(0,0)] & W, W if left else 0)
            if (1,2) not in grid.standalone:
                self.assertEqual(flags[(0,1)], N if bottom else 0)
                self.assertEqual(flags[(1,1)], N if bottom else 0)
            else:
                # The bottom row's P2 sits below P1 inside the node.
                self.assertEqual(flags[(1,1)] | flags[(1,2)] | flags[(0,1)], 0)
            # A and B face C and P1 above; P0 faces the hole above.
            self.assertEqual(flags[(0,0)] & S, S if top else 0)
            self.assertEqual(flags[(1,0)], S if top else 0)
            self.assertEqual(flags[(2,0)] & (S|N|W), 0)
            # Inside the node the ordinary flags already hold these links.
            for e,(x,y) in enumerate(grid.endpoints):
                self.assertEqual(grid.flags[e] & cross_flags(design,node)[e], 0)
        chiplet=build('chiplet',1,2,2)
        for node in chiplet.nodes():
            self.assertFalse(any(cross_flags(chiplet,node)))

    def test_chip_grid_is_the_closed_form_route_shape(self):
        from neighbor_topology import closed_form_rows
        self.assertEqual(closed_form_rows(topology(build('non-chiplet',1,4,4))),8)
        self.assertEqual(closed_form_rows(topology(build('non-chiplet',1,2,2))),4)
        text=emit(build('non-chiplet',1,4,4),build('non-chiplet',1,4,4).nodes()[0])
        for line in ('typedef 12 LAYOUT_CHIP_NEIGHBOR_WIDTH;','typedef 9 LAYOUT_CHIP_NEIGHBOR_HEIGHT;',
                     'typedef 8 LAYOUT_CHIP_NEIGHBOR_ROWS;','typedef 3 LAYOUT_SPILL_WIDTH;',
                     'typedef 2 LAYOUT_SPILL_HEIGHT;','layout_neighbor_cross_flags'):
            self.assertIn(line,text)
        d=build('chiplet',2,1,1)
        text=emit(d,d.nodes()[0])
        self.assertIn('typedef 0 LAYOUT_SPILL_WIDTH;',text)
        self.assertIn('typedef 4 LAYOUT_CHIP_NEIGHBOR_ROWS;',text)
        from neighbor_topology import NeighborTopology
        self.assertIsNone(closed_form_rows(NeighborTopology(3,2,((1,0),),((0,0),(1,1),(0,1)))))

    def test_partitioned_chiplet_spill_stays_inside_each_chiplet(self):
        from neighbor_topology import cross_flags, origin
        d = build('chiplet', 4, 2, 2, dam_grid=(2, 2))
        self.assertTrue(d.is_partitioned_chiplet())
        self.assertEqual((d.chiplet_grid_x, d.chiplet_grid_y), (2, 2))
        self.assertEqual((d.grid_x, d.grid_y), (4, 4))
        self.assertEqual(len(d.node_classes()), 4)
        for chip in d.chiplets():
            cn = d.chiplet_nodes(chip)
            self.assertEqual(len(cn), 4)
            self.assertEqual([origin(d, n) for n in cn], [(0, 0), (6, 0), (0, 4), (6, 4)])
            self.assertEqual([d.spill_peers(n) for n in cn], [10, 9, 6, 5])
        nodes = d.nodes()
        for a, al, b, bl in d.links():
            if al >= nodes[a].lanes:
                self.assertTrue(d.same_chiplet(nodes[a], nodes[b]))
        for key, group in d.node_classes().items():
            text = emit(d, group[0])
            self.assertIn('typedef 12 LAYOUT_CHIP_NEIGHBOR_WIDTH;', text)
            self.assertIn('typedef 9 LAYOUT_CHIP_NEIGHBOR_HEIGHT;', text)
            self.assertIn('typedef 8 LAYOUT_CHIP_NEIGHBOR_ROWS;', text)
            self.assertTrue(any(cross_flags(d, group[0])))

    def test_disconnected_custom_routes_are_invalid(self):
        from neighbor_topology import NeighborTopology
        grid=NeighborTopology(3,1,((0,0),(2,0)),())
        self.assertEqual(grid.routes,(-1,-1,-1,-1))

    def test_no_memory_has_router_only_slot(self):
        design=Design({'grid':[['Rsv']], 'partition':{'col_widths':[1],'row_heights':[1]}})
        grid=topology(design,design.nodes()[0])
        self.assertEqual(grid.slots,(-1,))
        self.assertEqual(grid.endpoints,())

    def test_non_chiplet_io_hole_overflow_consistent_between_local_and_chip(self):
        from neighbor_topology import origin
        for args, expected_ios in (
            (('non-chiplet', 1, 4, 4), 11),
            (('non-chiplet', 1, 2, 2), 5),
            (('non-chiplet', 2, 2, 2), 12),
        ):
            design = build(*args)
            grid = topology(design)
            self.assertEqual(len(grid.io), expected_ios)
            # Seam links remain valid across all nodes (no grid-edge mismatch).
            self.assertGreater(len(design.links()), 0)
            shifted_local_io = []
            for node in design.nodes():
                local = topology(design, node)
                holes = local.width * local.height - len(local.standalone) - len(local.embedded)
                self.assertEqual(len(local.io), min(len(node.units('IO')), holes))
                self.assertEqual(len(set(local.endpoints)), len(local.endpoints))
                ox, oy = origin(design, node)
                shifted_local_io.extend((ox + x, oy + y) for x, y in local.io)
            # Per-node and full-chip IO placements match in coordinates and order
            # (never drop all IOs on a tight corner node or steal another node's hole).
            self.assertEqual(tuple(shifted_local_io), grid.io)


if __name__ == '__main__':
    unittest.main()
