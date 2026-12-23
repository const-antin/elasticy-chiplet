//! Instantiate the same iteration graph for Scan prefixes and Reduce feedback.

use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{self, IterationBody, NodeMeta};
use crate::compiler::graph::tile::SymTileDim;
use crate::step_perf_parser::NodeVec;

/// Allocate a fresh channel for each consumer. Results are consumers too:
/// a value can simultaneously feed back and be read by another field.
pub(crate) fn emit_body(
    body: &IterationBody,
    states: &[ChannelID],
    elements: &[ChannelID],
    outputs: &[ChannelID],
    tiles: &[[SymTileDim; 2]],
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
    for (args, external) in [(&body.states, states), (&body.elements, elements)] {
        for (i, (&edge, &src)) in args.iter().zip(external).enumerate() {
            let size = if tiles.len() == 1 {
                &tiles[0]
            } else {
                &tiles[i]
            };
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
    for m in &body.maps {
        let inputs = m
            .inputs
            .iter()
            .map(|e| ports.get_mut(e).unwrap().remove(0))
            .collect();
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
