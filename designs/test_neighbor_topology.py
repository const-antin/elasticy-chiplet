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
        self.assertEqual((grid.width, grid.height), (16,9))
        self.assertEqual((len(grid.standalone),len(grid.embedded)), (36,48))
        self.assertEqual(len(set(grid.endpoints)),84)
        self.assertEqual(sum(i >= 0 for i in grid.slots),84)
        self.assertEqual(sum(i < 0 for i in grid.slots),60)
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
        for design in (build('non-chiplet',1,4,4),build('chiplet',2,2,2)):
            for node in design.nodes():
                grid=topology(design,node)
                self.assertEqual(len(grid.endpoints),len(node.units('PMU'))+3*len(node.units('MMU')))
                occupied=set(grid.endpoints)
                for i,(x,y) in enumerate(grid.endpoints):
                    self.assertEqual(grid.slots[y*grid.width+x],i)
                    expected=sum(1<<b for b,(dx,dy) in enumerate(((0,1),(0,-1),(-1,0),(1,0))) if (x+dx,y+dy) in occupied)
                    self.assertEqual(grid.flags[i],expected)
                for i in range(0,len(grid.embedded),3):
                    a,b,c=grid.embedded[i:i+3]
                    own=(a[0]+1,a[1])
                    self.assertIn(own,grid.standalone)
                    self.assertEqual(b,(own[0]+1,own[1]))
                    self.assertEqual(c,(own[0]+2,own[1]))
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
            endpoints = pmus+3*n*n
            self.assertLessEqual(endpoints,128)
            self.assertEqual(3*n+pmus+n*n, 2*n*n+4*n+n*n)
            self.assertLessEqual(3*n+pmus+n*n,64)
            for e in range(endpoints):
                if e < pmus:
                    x,y = 4*(e%n)+1,e//n
                else:
                    m,b = divmod(e-pmus,3)
                    x,y = 4*(m%n)+(0 if b==0 else b+1),2*(m//n)
                self.assertEqual(grid.endpoints[e],(x,y))
                if x%4 == 1:
                    dense = y*n+x//4
                elif y%2 == 0 and y < 2*n:
                    dense = pmus+3*((y//2)*n+x//4)+(0 if x%4==0 else x%4-1)
                else:
                    dense = -1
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
            source_occupied=fx%4==1 or (fy%2==0 and fy<2*n)
            target_occupied=tx%4==1 or (ty%2==0 and ty<2*n)
            if source_occupied and target_occupied:
                backbone=(fx//4)*4+1
                if fx//4 != tx//4:
                    if fy%2==0 and fy<2*n: return 3 if tx>fx else 2
                    elif ty>fy and fy+1<2*n: return 0
                    else: return 1
                if fy!=ty and fx!=backbone: return 3 if backbone>fx else 2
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

    def test_disconnected_custom_routes_are_invalid(self):
        from neighbor_topology import NeighborTopology
        grid=NeighborTopology(3,1,((0,0),(2,0)),())
        self.assertEqual(grid.routes,(-1,-1,-1,-1))

    def test_no_memory_has_router_only_slot(self):
        design=Design({'grid':[['Rsv']], 'partition':{'col_widths':[1],'row_heights':[1]}})
        grid=topology(design,design.nodes()[0])
        self.assertEqual(grid.slots,(-1,))
        self.assertEqual(grid.endpoints,())


if __name__ == '__main__':
    unittest.main()
