//! Color DAG utilities: topological sorting and cycle contraction for context graphs.

use std::collections::{HashMap, HashSet};

/// Topologically sort a directed graph of "colors" (contexts) using Kahn's
/// algorithm, breaking ties among simultaneously-ready colors by ascending
/// color id so the result is deterministic — a DAG generally has many valid
/// linear extensions, and non-deterministic output would be a bad property
/// for a research artifact.
///
/// Panics if `color_edges` isn't actually acyclic (some colors never become
/// ready), naming the stuck colors and one example edge between them.
pub fn topological_color_order(
    all_colors: &HashSet<usize>,
    color_edges: &HashMap<usize, HashSet<usize>>,
) -> Vec<usize> {
    use std::collections::BTreeSet;

    for (&src, dsts) in color_edges {
        assert!(
            all_colors.contains(&src),
            "topological_color_order: color_edges references color {src} not present in all_colors"
        );
        for &dst in dsts {
            assert!(
                all_colors.contains(&dst),
                "topological_color_order: color_edges references color {dst} not present in all_colors"
            );
        }
    }

    let mut in_degree: HashMap<usize, usize> = all_colors.iter().map(|&c| (c, 0)).collect();
    for dsts in color_edges.values() {
        for &dst in dsts {
            *in_degree.entry(dst).or_insert(0) += 1;
        }
    }

    let mut ready: BTreeSet<usize> = in_degree.iter()
        .filter(|(_, &deg)| deg == 0)
        .map(|(&c, _)| c)
        .collect();

    let mut order: Vec<usize> = Vec::new();
    while let Some(&color) = ready.iter().next() {
        ready.remove(&color);
        order.push(color);
        if let Some(dsts) = color_edges.get(&color) {
            let mut sorted_dsts: Vec<usize> = dsts.iter().copied().collect();
            sorted_dsts.sort_unstable();
            for dst in sorted_dsts {
                let deg = in_degree.get_mut(&dst).expect("edge target missing from all_colors");
                *deg -= 1;
                if *deg == 0 {
                    ready.insert(dst);
                }
            }
        }
    }

    if order.len() != all_colors.len() {
        let placed: HashSet<usize> = order.iter().copied().collect();
        let mut stuck: Vec<usize> = all_colors.iter().copied()
            .filter(|c| !placed.contains(c))
            .collect();
        stuck.sort_unstable();
        let example_edge = color_edges.iter()
            .filter(|(src, _)| stuck.contains(src))
            .find_map(|(&src, dsts)| {
                dsts.iter().copied().find(|d| stuck.contains(d)).map(|dst| (src, dst))
            });
        panic!(
            "topological_color_order: colors {:?} do not form a DAG (cycle detected){}",
            stuck,
            example_edge
                .map(|(a, b)| format!(" — example edge: color {a} -> color {b}"))
                .unwrap_or_default(),
        );
    }

    order
}

/// Contract any strongly-connected components in a color dependency graph
/// into single merged "super-color" groups, so the resulting condensation
/// graph is always a DAG (an SCC condensation is provably acyclic). Colors
/// that aren't part of any cycle end up in their own singleton group,
/// unchanged. Returns the groups (each a sorted `Vec` of one or more
/// original colors) and the condensed edges between group indices
/// (`0..groups.len()`).
pub fn contract_color_cycles(
    all_colors: &HashSet<usize>,
    color_edges: &HashMap<usize, HashSet<usize>>,
) -> (Vec<Vec<usize>>, HashMap<usize, HashSet<usize>>) {
    // reachable[c] = every color reachable from c (including c itself).
    let mut reachable: HashMap<usize, HashSet<usize>> = HashMap::new();
    for &start in all_colors {
        let mut visited: HashSet<usize> = HashSet::new();
        let mut stack = vec![start];
        visited.insert(start);
        while let Some(u) = stack.pop() {
            if let Some(dsts) = color_edges.get(&u) {
                for &v in dsts {
                    if visited.insert(v) {
                        stack.push(v);
                    }
                }
            }
        }
        reachable.insert(start, visited);
    }

    // Two colors are in the same strongly-connected component iff each
    // reaches the other.
    let mut sorted_colors: Vec<usize> = all_colors.iter().copied().collect();
    sorted_colors.sort_unstable();

    let mut color_to_group: HashMap<usize, usize> = HashMap::new();
    let mut groups: Vec<Vec<usize>> = Vec::new();
    for &c in &sorted_colors {
        if color_to_group.contains_key(&c) {
            continue;
        }
        let mut group = vec![c];
        for &other in &sorted_colors {
            if other == c || color_to_group.contains_key(&other) {
                continue;
            }
            if reachable[&c].contains(&other) && reachable[&other].contains(&c) {
                group.push(other);
            }
        }
        group.sort_unstable();
        let gi = groups.len();
        for &member in &group {
            color_to_group.insert(member, gi);
        }
        groups.push(group);
    }

    let mut condensed_edges: HashMap<usize, HashSet<usize>> = HashMap::new();
    for (&src, dsts) in color_edges {
        let src_g = color_to_group[&src];
        for &dst in dsts {
            let dst_g = color_to_group[&dst];
            if src_g != dst_g {
                condensed_edges.entry(src_g).or_default().insert(dst_g);
            }
        }
    }

    (groups, condensed_edges)
}
