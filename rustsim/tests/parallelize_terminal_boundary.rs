use dam::{simulation::{ProgramBuilder, RunOptions}, utility_contexts::GeneratorContext};
use compiler::compiler::df::{
    data::{Message, Tile},
    operators::{Flatten, PromoteOuter, Rotate, StepParallelize, TiledReshape},
    test_utils::test_utils::{data_then_end, tile_msg, Collector},
};
use std::sync::{Arc, Mutex};

// Exercise production DFSIM operators corresponding to the compiler lowering,
// including the downstream reshape that exposed the GEMM failure.
#[test]
fn split_lanes_close_independently_without_changing_payload_or_end() {
    for lanes in [2, 4] {
        for per_lane in [1, 2, 5] {
            for physical_tiles in [1, 3] {
                let mut pb = ProgramBuilder::default();
                let (send, recv) = pb.unbounded::<Message>();
                let count = lanes * per_lane * physical_tiles;
                let input = data_then_end((0..count).map(|i| tile_msg(i as u128,
                    if i + 1 == count { 3 } else if (i+1) % physical_tiles == 0 { 2 } else { 1 },
                    0, false)).collect());
                pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()), send));
                let (body_s, body_r) = pb.unbounded::<Message>();
                pb.add_child(Flatten::new(3, recv, body_s));
                let mut outputs = Vec::new();
                let mut results = Vec::new();
                for _ in 0..lanes {
                    let (s, r) = pb.unbounded::<Message>(); outputs.push(s);
                    let (a_s,a_r) = pb.unbounded::<Message>();
                    let (b_s,b_r) = pb.unbounded::<Message>();
                    let (p_s,p_r) = pb.unbounded::<Message>();
                    let (o_s,o_r) = pb.unbounded::<Message>();
                    pb.add_child(Rotate::new(r,a_s,b_s));
                    pb.add_child(PromoteOuter::new(a_r,b_r,p_s));
                    pb.add_child(TiledReshape::new(per_lane as _,1,physical_tiles as _,Tile{data:0, ..Default::default() },p_r,o_s));
                    let result = Arc::new(Mutex::new(Vec::new()));
                    pb.add_child(Collector::new(o_r,result.clone())); results.push(result);
                }
                pb.add_child(StepParallelize::new(body_r,outputs,lanes,2,vec![1;lanes]));
                assert!(pb.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
                for (lane,result) in results.iter().enumerate() {
                    let result = result.lock().unwrap();
                    assert_eq!(result.len(),per_lane*physical_tiles+1);
                    assert!(matches!(result.last(),Some(Message::End)));
                    for (i,msg) in result[..result.len()-1].iter().enumerate() {
                        let Message::Tile(t) = msg else {panic!("expected tile")};
                        let logical = i / physical_tiles;
                        let physical = i % physical_tiles;
                        assert_eq!(t.tile.data, ((logical*lanes+lane)*physical_tiles+physical) as u128);
                        assert_eq!(t.st, if i+2 == result.len() {4} else if physical+1 == physical_tiles {2} else {1},
                            "lanes={lanes}, per_lane={per_lane}, physical_tiles={physical_tiles}, lane={lane}, i={i}");
                        assert_eq!(t.t_st,0);
                    }
                }
            }
        }
    }
}
