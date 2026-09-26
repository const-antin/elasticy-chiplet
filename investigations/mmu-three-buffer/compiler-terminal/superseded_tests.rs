use super::*;
use crate::hwsim::hwsim_df::{data::{Message, TaggedTile, Tile}, operators as df};
use dam::{channel::Receiver, context::Context, simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions}, utility_contexts::GeneratorContext};
use std::sync::{Arc, Mutex};

// The shared weight reader's actual frontend topology: five reader axes,
// flatten to one, round-robin logical tiles, then restore three static axes.
fn shared_reader(lane_tiles: usize) -> Vec<Box<dyn Node>> {
    let tile = [Static(256), Static(128)];
    let mut edge = ChannelID::new();
    let shape = vec![Static(1), Static(1), Static(1), Static(lane_tiles), Static(4)];
    let mut reader = nodes::AddressReader::new_with_tile_size(edge, 0, tile.clone(), shape.clone(),
        vec![Static(1); 5], shape.clone(), false, Scalar::FP32(0.0));
    reader.meta.out_shape = Some(shape);
    let mut graph: Vec<Box<dyn Node>> = vec![Box::new(reader)];
    for rank in (1..=4).rev() {
        let out = ChannelID::new();
        let mut flat = nodes::Flatten::new_with_tile_size(edge, out, vec![rank], tile.clone());
        flat.meta.out_shape = Some([vec![Static(1); rank-1], vec![Static(4*lane_tiles)]].concat());
        graph.push(Box::new(flat));
        edge = out;
    }
    let outputs: Vec<_> = (0..4).map(|_| ChannelID::new()).collect();
    let mut split = nodes::StepParallelize::new_with_tile_size(edge, outputs.clone(), 0, vec![1; 4], tile.clone(), None);
    split.meta.out_shape = Some(vec![Static(4*lane_tiles)]); // Current parser copies the input shape.
    graph.push(Box::new(split));
    for mut edge in outputs {
        for axis in 1..=3 {
            let out = ChannelID::new();
            let mut restore = nodes::Reshape::new_with_tile_size(edge, out, None, vec![0], vec![lane_tiles], None, tile.clone());
            restore.meta.out_shape = Some([vec![Static(1); axis], vec![Static(lane_tiles)]].concat());
            graph.push(Box::new(restore));
            edge = out;
        }
    }
    graph
}

fn extent(dim: &SymTileDim) -> usize {
    match dim { Static(n) => *n, _ => std::panic!("static fixture") }
}

fn stop_at(mut index: usize, shape: &[usize]) -> u8 {
    let mut stop = 0;
    for &dim in shape.iter().rev() {
        if index % dim != dim - 1 { break; }
        stop += 1;
        index /= dim;
    }
    stop
}

#[dam::dam_macros::context_macro]
struct Collector {
    input: Receiver<Message>,
    output: Arc<Mutex<Vec<Message>>>,
}
impl Collector {
    fn new(input: Receiver<Message>, output: Arc<Mutex<Vec<Message>>>) -> Self {
        let s = Self { input, output, context_info: Default::default() };
        s.input.attach_receiver(&s);
        s
    }
}
impl Context for Collector {
    fn init(&mut self) {}
    fn run(&mut self) {
        loop {
            let message = self.input.dequeue(&self.time).unwrap().data;
            let done = matches!(message, Message::End);
            self.output.lock().unwrap().push(message);
            self.time.incr_cycles(1);
            if done { return; }
        }
    }
}

#[test]
fn lowered_shared_reader_restores_every_lane_terminal_and_preserves_payloads() {
    for lane_tiles in [1, 2, 4] {
        let lowered = Downtiler::downtile_uniform(shared_reader(lane_tiles), 16, 1);
        let mut pb = ProgramBuilder::default();
        let mut senders = HashMap::new();
        let mut receivers = HashMap::new();
        for edge in lowered.iter().flat_map(|n| n.get_outputs()) {
            let (s, r) = pb.bounded(2);
            senders.insert(edge, s);
            receivers.insert(edge, r);
        }
        let consumed: HashSet<_> = lowered.iter().flat_map(|n| n.get_inputs()).collect();
        let terminals: Vec<_> = lowered.iter().flat_map(|n| n.get_outputs()).filter(|e| !consumed.contains(e)).collect();
        let mut collected = Vec::new();
        for edge in terminals {
            let output = Arc::new(Mutex::new(Vec::new()));
            pb.add_child(Collector::new(receivers.remove(&edge).unwrap(), output.clone()));
            collected.push(output);
        }
        for node in &lowered {
            if let Some(n) = node.as_any().downcast_ref::<nodes::AddressReader>() {
                let shape: Vec<_> = n.out_shape_tiled.iter().map(extent).collect();
                let messages: Vec<_> = (0..shape.iter().product()).map(|i| Message::Tile(TaggedTile {
                    tile: Tile {data: i as u128}, st: stop_at(i, &shape), t_st: 0,
                })).chain(std::iter::once(Message::End)).collect();
                pb.add_child(GeneratorContext::new(move || messages.clone().into_iter(), senders.remove(&n.output).unwrap()));
            } else if let Some(n) = node.as_any().downcast_ref::<nodes::Flatten>() {
                pb.add_child(df::Flatten::new(n.ranks[0] as u8, receivers.remove(&n.input).unwrap(), senders.remove(&n.output).unwrap()));
            } else if let Some(n) = node.as_any().downcast_ref::<nodes::StepParallelize>() {
                let outputs = n.outputs.iter().map(|e| senders.remove(e).unwrap()).collect();
                pb.add_child(df::StepParallelize::new(receivers.remove(&n.input).unwrap(), outputs, n.outputs.len(), n.rank as u8, n.switch_cycles.clone()));
            } else if let Some(n) = node.as_any().downcast_ref::<nodes::TiledReshape>() {
                pb.add_child(df::TiledReshape::new(n.chunk_size as u8, extent(&n.rank_1_elements) as u8,
                    extent(&n.rank_2_elements) as u8, Tile {data: 0}, receivers.remove(&n.input).unwrap(), senders.remove(&n.output).unwrap()));
            } else { std::panic!("unexpected lowered node: {node:?}"); }
        }
        let program = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        assert!(program.run(RunOptions::default()).passed());
        assert_eq!(collected.len(), 4);
        let shape = [1, 1, 1, lane_tiles, 16, 8];
        for (lane, output) in collected.iter().enumerate() {
            let messages = output.lock().unwrap();
            assert_eq!(messages.len(), lane_tiles*128 + 1);
            assert!(matches!(messages.last(), Some(Message::End)));
            for (i, message) in messages[..messages.len()-1].iter().enumerate() {
                let Message::Tile(t) = message else { std::panic!("early End"); };
                assert_eq!(t.tile.data, ((i/128*4 + lane)*128 + i%128) as u128);
                assert_eq!(t.st, stop_at(i, &shape), "lane_tiles={lane_tiles}, lane={lane}, beat={i}");
            }
        }
    }
}

#[test]
fn static_lane_repair_requires_balanced_flat_static_restore_contract() {
    for count in [1, 2, 4, 65535] {
        let graph = shared_reader(count);
        let split = graph[5].as_any().downcast_ref::<nodes::StepParallelize>().unwrap();
        assert_eq!(Downtiler::new(16, &graph).static_parallel_restore_count(split), Some(count));
    }
    let graph = shared_reader(65536);
    let split = graph[5].as_any().downcast_ref::<nodes::StepParallelize>().unwrap();
    assert_eq!(Downtiler::new(16, &graph).static_parallel_restore_count(split), None);
    for case in 0..11 {
        let mut graph = shared_reader(2);
        let mut split = graph[5].as_any().downcast_ref::<nodes::StepParallelize>().unwrap().clone();
        match case {
            0 => split.rank = 1,
            1 => split.switch_cycles = vec![2; 4],
            2 => split.switch_cycles.pop().map(|_| ()).unwrap(),
            3 => graph[4].get_meta_mut().out_shape = Some(vec![Static(7)]),
            4 => graph[4].get_meta_mut().out_shape = Some(vec![Static(0)]),
            5 => graph[4].get_meta_mut().out_shape = Some(vec![Static(2), Static(4)]),
            6 => graph[4].get_meta_mut().out_shape = None,
            7 => { graph.remove(6); }, // No immediate static restore on lane zero.
            8 => graph[6].get_meta_mut().out_shape = Some(vec![Static(3), Static(2)]),
            9 => { graph.push(graph[6].clone_box()); }, // Shared consumers are not rewritten.
            10 => split.meta.parallel_factor = 2,
            _ => unreachable!(),
        }
        assert_eq!(Downtiler::new(16, &graph).static_parallel_restore_count(&split), None, "case {case}");
    }
}

#[test]
fn normalization_metadata_has_no_new_logical_axis() {
    let lowered = Downtiler::downtile_uniform(shared_reader(2), 16, 1);
    let split = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::StepParallelize>()).unwrap();
    for edge in &split.outputs {
        let flatten = lowered.iter().find(|n| n.get_inputs().contains(edge)).unwrap();
        let flatten = flatten.as_any().downcast_ref::<nodes::Flatten>().unwrap();
        assert_eq!(flatten.ranks, vec![3]);
        let close = lowered.iter().find(|n| n.get_inputs().contains(&flatten.output)).unwrap();
        let close = close.as_any().downcast_ref::<nodes::TiledReshape>().unwrap();
        assert_eq!(close.chunk_size, 2);
        assert_eq!(close.meta.out_shape, Some(vec![Static(2), Static(16), Static(8)]));
    }
}
