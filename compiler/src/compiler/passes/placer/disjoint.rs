use super::*;

// A saturated stream needs an exclusive directed path even when another
// stream only carries a short burst of partials at the end of a loop.
struct Search {
    paths: Vec<Vec<u128>>,
    sites: Vec<Vec<usize>>,
    neighbors: Vec<Vec<(usize, bool, u32)>>,
    placed: Vec<Option<usize>>,
    remaining: usize,
    best: Option<(u32, Vec<usize>)>,
}

impl Search {
    fn visit(&mut self, used: u32, full: u128, other: u128, cost: u32) {
        if self.remaining == 0 || self.best.as_ref().is_some_and(|(score, _)| cost >= *score) {
            return;
        }
        self.remaining -= 1;
        // Place the most constrained group first. Prefer more assigned
        // neighbors, then higher incident demand, breaking ties by index.
        let mut next = None;
        let mut best_key = (usize::MAX, 0, 0);
        let mut options = Vec::new();
        for (i, sites) in self.sites.iter().enumerate() {
            if self.placed[i].is_some() {
                continue;
            }
            let mut candidates = Vec::new();
            'candidate: for &p in sites {
                if used & (1 << p) != 0 {
                    continue;
                }
                let (mut h, mut l, mut delta) = (full, other, 0u32);
                for &(j, out, w) in &self.neighbors[i] {
                    let Some(q) = self.placed[j] else { continue };
                    let path = if out {
                        self.paths[p][q]
                    } else {
                        self.paths[q][p]
                    };
                    if path & h != 0 {
                        continue 'candidate;
                    }
                    if w == FULL_RATE {
                        if path & l != 0 {
                            continue 'candidate;
                        }
                        h |= path;
                    } else {
                        l |= path;
                    }
                    delta += w * path.count_ones();
                }
                candidates.push((delta, p, h, l));
            }
            if candidates.is_empty() {
                return;
            }
            let links = &self.neighbors[i];
            let key = (
                candidates.len(),
                usize::MAX
                    - links
                        .iter()
                        .filter(|(j, _, _)| self.placed[*j].is_some())
                        .count(),
                usize::MAX - links.iter().map(|&(_, _, w)| w as usize).sum::<usize>(),
            );
            if key < best_key {
                best_key = key;
                next = Some(i);
                options = candidates;
            }
        }
        let Some(i) = next else {
            self.best = Some((cost, self.placed.iter().map(|p| p.unwrap()).collect()));
            return;
        };
        options.sort_unstable();
        for (delta, p, h, l) in options {
            self.placed[i] = Some(p);
            self.visit(used | (1 << p), h, l, cost + delta);
            self.placed[i] = None;
            if self.remaining == 0 {
                break;
            }
        }
    }
}

pub(super) fn place(problem: &PlacementProblem, budget: usize) -> Option<PlacementState> {
    let n = problem.groups.len();
    let cols = problem.fabric.cols();
    let size = cols * problem.fabric.rows();
    // Four directed links per tile fit into one 128-bit mask.
    // Leave complex constraints and unsolved instances to annealing.
    if n == 0
        || !problem.connections.iter().any(|e| e.weight == FULL_RATE)
        || size > 32
        || n > size
        || problem.num_clusters() > 1
        || !problem.co_location_sets.is_empty()
        || problem.connections.iter().any(|e| e.weight > FULL_RATE)
    {
        return None;
    }
    let sites = problem
        .groups
        .iter()
        .map(|g| {
            problem
                .fabric
                .tiles_of_type(g.tile_type)
                .into_iter()
                .map(|(r, c)| r * cols + c)
                .collect()
        })
        .collect();
    let mut paths = vec![vec![0u128; size]; size];
    for (p, row) in paths.iter_mut().enumerate() {
        for (q, mask) in row.iter_mut().enumerate() {
            CongestionMap::xy_links(
                (p / cols, p % cols),
                (q / cols, q % cols),
                (1, 1),
                &mut |l| {
                    let dir = if l.c1 < l.c2 {
                        0
                    } else if l.c1 > l.c2 {
                        1
                    } else if l.r1 < l.r2 {
                        2
                    } else {
                        3
                    };
                    *mask |= 1u128 << (4 * (l.r1 * cols + l.c1) + dir);
                },
            );
        }
    }
    let ids: HashMap<_, _> = problem
        .groups
        .iter()
        .enumerate()
        .map(|(i, g)| (g.id, i))
        .collect();
    let mut neighbors = vec![vec![]; n];
    for e in &problem.connections {
        let i = *ids.get(&e.src)?;
        let j = *ids.get(&e.dst)?;
        neighbors[i].push((j, true, e.weight));
        neighbors[j].push((i, false, e.weight));
    }
    let mut solver = Search {
        paths,
        sites,
        neighbors,
        placed: vec![None; n],
        best: None,
        remaining: budget,
    };
    solver.visit(0, 0, 0, 0);
    let (cost, placement) = solver.best?;
    eprintln!(
        "Disjoint XY placement: {} search nodes, weighted length {}",
        budget - solver.remaining, cost
    );
    let mut result = PlacementState::new();
    for (g, p) in problem.groups.iter().zip(placement) {
        result.place(g.id, p / cols, p % cols);
    }
    assert_placement_legal(&problem.fabric, &result, &problem.groups);
    Some(result)
}
