//! Instantiate the same iteration graph for Scan prefixes and Reduce feedback.

use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{self, IterationBody, NodeMeta};
use crate::compiler::graph::tile::SymTileDim;
use crate::step_perf_parser::NodeVec;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ForkBuffers {
    None,
    Shortcuts,
    IncludeStateTaps,
}

/// Allocate a fresh channel for each consumer. Results are consumers too:
/// a value can simultaneously feed back and be read by another field.
pub(crate) fn emit_body(
    body: &IterationBody,
    states: &[ChannelID],
    elements: &[ChannelID],
    outputs: &[ChannelID],
    state_tiles: &[[SymTileDim; 2]],
    element_tiles: &[[SymTileDim; 2]],
    extra_taps: &[(ChannelID, ChannelID)],
    buffers: ForkBuffers,
    meta: &NodeMeta,
    emitted: &mut NodeVec,
) {
    assert_eq!(states.len(), body.states.len());
    assert_eq!(elements.len(), body.elements.len());
    assert_eq!(outputs.len(), body.outputs.len());
    let mut taps = HashMap::<ChannelID, Vec<ChannelID>>::new();
    for edge in body.maps.iter().flat_map(|m| &m.inputs) {
        taps.entry(*edge).or_default().push(ChannelID::new());
    }
    for (edge, outer) in body.outputs.iter().zip(outputs) {
        taps.entry(*edge).or_default().push(*outer);
    }
    for &(edge, outer) in extra_taps {
        taps.entry(edge).or_default().push(outer);
    }
    let bind =
        |edge: ChannelID, src: Option<ChannelID>, size: &[SymTileDim; 2], emitted: &mut NodeVec| {
            let dest = &taps[&edge];
            if src.is_none() && dest.len() == 1 {
                return dest[0];
            }
            let raw = src.unwrap_or_else(ChannelID::new);
            // The PMU ring has room for feedback plus one external tap.
            // Split additional readers outside the strongly connected component.
            let mut dest = dest.clone();
            if dest.len() > 2 && body.outputs.contains(&edge) {
                let feedback = dest.pop().unwrap();
                let tap = ChannelID::new();
                let mut inner =
                    nodes::Broadcast::new_with_tile_size(raw, vec![feedback, tap], size.clone());
                inner.meta = meta.clone();
                emitted.push(Box::new(inner));
                let mut outer = nodes::Broadcast::new_with_tile_size(tap, dest, size.clone());
                outer.meta = meta.clone();
                emitted.push(Box::new(outer));
                return raw;
            }
            let mut bc = nodes::Broadcast::new_with_tile_size(raw, dest, size.clone());
            bc.meta = meta.clone();
            emitted.push(Box::new(bc));
            raw
        };
    let mut sizes = HashMap::new();
    let mut streamed = std::collections::HashSet::new();
    let mut sources = HashMap::new();
    for (args, external, tiles) in [
        (&body.states, states, state_tiles),
        (&body.elements, elements, element_tiles),
    ] {
        assert_eq!(args.len(), tiles.len());
        for ((&edge, &src), size) in args.iter().zip(external).zip(tiles) {
            sizes.insert(edge, size.clone());
            if taps[&edge].len() == 1 && !body.outputs.contains(&edge) {
                sources.insert(edge, vec![src]);
            } else {
                bind(edge, Some(src), size, emitted);
            }
        }
    }
    streamed.extend(body.elements.iter().copied());
    let mut ports = taps.clone();
    ports.extend(sources);
    let mut paths = HashMap::<(ChannelID, ChannelID), usize>::new();
    let mut early = std::collections::HashSet::new();
    if buffers != ForkBuffers::None {
        use crate::compiler::graph::function::Operation;
        // A matrix branch has a separate MMU and a downstream Accum.
        // Decouple the external side operand feeding the shorter state
        // update, keeping the FIFO outside the feedback cycle.
        let mut matrix = std::collections::HashSet::new();
        for m in &body.maps {
            if m.func
                .operations
                .iter()
                .any(|(op, _)| matches!(op, Operation::Matmul(..) | Operation::MatmulT(..)))
            {
                matrix.insert(m.output);
            }
            if m.inputs.iter().any(|x| matrix.contains(x)) {
                for arm in body.maps.iter().filter(|a| {
                    m.inputs.contains(&a.output) && a.inputs.iter().any(|x| body.states.contains(x))
                }) {
                    early.insert(arm.output);
                }
            }
        }
        for &arg in body.elements.iter().chain(&body.states) {
            paths.insert((arg, arg), 0);
            for m in &body.maps {
                if let Some(depth) = m
                    .inputs
                    .iter()
                    .filter_map(|&e| paths.get(&(arg, e)))
                    .max()
                    .copied()
                {
                    paths.insert((arg, m.output), depth + 1);
                }
            }
        }
    }
    for m in &body.maps {
        let mut inputs: Vec<_> = m
            .inputs
            .iter()
            .map(|e| ports.get_mut(e).unwrap().remove(0))
            .collect();
        // An operand used both directly and via a longer path can exhaust
        // the fork's credits before its partner reaches the reconvergence.
        for (&arg, input) in m.inputs.iter().zip(&mut inputs) {
            // The old state can reconverge with its own update. The new
            // state can also feed a side branch together with raw input.
            // Buffer those side reads, keeping the return path direct.
            let depth = paths.get(&(arg, m.output)).copied().unwrap_or(0);
            let state_tap = buffers == ForkBuffers::IncludeStateTaps
                && ((body.states.contains(&arg) && depth >= 2)
                    || (body.outputs.contains(&arg)
                        && m.inputs.iter().any(|e| body.elements.contains(e))));
            if state_tap
                || (body.elements.contains(&arg) && depth >= 3)
                || (early.contains(&m.output)
                    && !body.states.contains(&arg)
                    && taps[&arg].len() > 1)
            {
                let read = ChannelID::new();
                let token = ChannelID::new();
                let mut fifo = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![*input],
                    vec![token],
                    vec![token],
                    vec![read],
                    1,
                    vec![],
                    false,
                    None,
                    nodes::next_id(),
                    sizes[&arg].clone(),
                );
                fifo.passthrough = true;
                fifo.storage_limit = Some(0x8000_0000 | 64);
                fifo.meta = meta.clone();
                emitted.push(Box::new(fifo));
                *input = read;
            }
        }
        let size = m.tile_size.clone().unwrap_or_else(|| {
            let mut size = sizes[&m.inputs[0]].clone();
            for e in &m.inputs[1..] {
                for (d, rhs) in size.iter_mut().zip(&sizes[e]) {
                    if matches!(d, SymTileDim::Static(1)) {
                        *d = rhs.clone();
                    }
                }
            }
            size
        });
        sizes.insert(m.output, size.clone());
        let mut fanout = Vec::new();
        let raw = bind(m.output, None, &size, &mut fanout);
        let mut map = nodes::Map::new_with_tile_size(inputs, raw, m.func.clone(), size);
        let data = m.inputs.iter().rposition(|id| streamed.contains(id));
        if data.is_some() {
            streamed.insert(m.output);
        }
        map.st_from_input = if m.inputs.len() > 1 {
            data.or(m.st_from_input)
        } else {
            m.st_from_input
        };
        map.meta = meta.clone();
        emitted.push(Box::new(map));
        emitted.extend(fanout);
    }
}
