use dam::{simulation::{ProgramBuilder, RunOptions}, utility_contexts::GeneratorContext};
use compiler::compiler::df::{
    data::{Message, Tile}, operators::{Flatten, StepParallelize, Accum},
    test_utils::test_utils::{data_then_end, tile_msg, Collector},
};
use std::sync::{Arc, Mutex};

// The compiler clips only the old global closure. Routing retains every
// remaining inner stop tag; End terminates each lane independently.
fn run(lanes: usize, physical: usize, accumulate: bool) -> Vec<Vec<Message>> {
    let mut pb = ProgramBuilder::default();
    let per_lane = 3;
    let count = lanes * per_lane * physical;
    let input = data_then_end((0..count).map(|i| tile_msg((i+1) as u128,
        if i+1 == count {3} else if (i+1)%physical == 0 {2} else {1},
        7, false)).collect());
    let (tx, rx) = pb.unbounded::<Message>();
    pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()), tx));
    let (tx, rx_body) = pb.unbounded::<Message>();
    pb.add_child(Flatten::new(3, rx, tx));
    let mut outputs = vec![];
    let mut results = vec![];
    for _ in 0..lanes {
        let (tx, rx) = pb.bounded::<Message>(1); outputs.push(tx);
        let rx = if accumulate {
            let (tx, result) = pb.bounded::<Message>(1);
            pb.add_child(Accum::new(3, |a,b| Tile{data:a.data+b.data, ..Default::default() }, rx, tx));
            result
        } else {rx};
        let values = Arc::new(Mutex::new(vec![]));
        pb.add_child(Collector::new(rx, values.clone())); results.push(values);
    }
    pb.add_child(StepParallelize::new(rx_body, outputs, lanes, 2, vec![1;lanes]));
    assert!(pb.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
    results.into_iter().map(|r| r.lock().unwrap().clone()).collect()
}
#[test]
fn flattened_lanes_keep_inner_tags_and_single_end_without_lookahead() {
    for lanes in [2,4] {for physical in [1,3] {
        for (lane, values) in run(lanes,physical,false).into_iter().enumerate() {
            assert_eq!(values.len(), 3*physical+1);
            assert_eq!(values.last(), Some(&Message::End));
            for (i,m) in values[..values.len()-1].iter().enumerate() {
                let source=((i/physical)*lanes+lane)*physical+i%physical;
                assert_eq!(*m,tile_msg((source+1) as u128,
                    if (i+1)%physical==0 {2} else {1},7,false));
            }
        }
    }}
}
#[test]
fn flattened_lane_accumulation_flushes_pending_sum_on_end() {
    for lanes in [2,4] {for physical in [1,3] {
        for (lane,values) in run(lanes,physical,true).into_iter().enumerate() {
            let sum=(0..3*physical).map(|i| (((i/physical)*lanes+lane)*physical+i%physical+1) as u128).sum();
            assert_eq!(values,vec![tile_msg(sum,3,0,false),Message::End]);
        }
    }}
}

#[test]
fn singleton_reshape_reconstructs_axes_without_inventing_global_closure() {
    use compiler::compiler::df::operators::Reshape;
    for input_st in [0,1] {
        let mut pb=ProgramBuilder::default();
        let (tx,rx)=pb.bounded::<Message>(1);
        let input=vec![tile_msg(7,input_st,9,false),Message::End];
        pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()),tx));
        let (tx,a)=pb.bounded::<Message>(1);
        pb.add_child(Reshape::new(0,1,rx,tx));
        let (tx,b)=pb.bounded::<Message>(1);
        pb.add_child(Reshape::new(0,1,a,tx));
        let values=Arc::new(Mutex::new(vec![]));
        pb.add_child(Collector::new(b,values.clone()));
        assert!(pb.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
        assert_eq!(*values.lock().unwrap(),vec![tile_msg(7,input_st+2,9,false),Message::End]);
    }
}
