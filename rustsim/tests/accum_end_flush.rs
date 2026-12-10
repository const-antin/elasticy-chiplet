use dam::{channel::Receiver, context::Context, simulation::{ProgramBuilder, RunOptions}, structures::ContextInfo, utility_contexts::GeneratorContext};
use compiler::compiler::df::{data::{Message, Tile}, operators::Accum,
    test_utils::test_utils::{data_then_end, tile_msg}};
use std::sync::{Arc,Mutex};

#[dam::dam_macros::context_macro]
struct SlowCollector {
    input: Receiver<Message>,
    values: Arc<Mutex<Vec<Message>>>,
}
impl SlowCollector {
    fn new(input: Receiver<Message>,values: Arc<Mutex<Vec<Message>>>) -> Self {
        let result=Self {input,values,context_info:ContextInfo::default()};
        result.input.attach_receiver(&result); result
    }
}
impl Context for SlowCollector {
    fn init(&mut self) {}
    fn run(&mut self) {
        self.time.incr_cycles(20);
        loop {
            let message=self.input.dequeue(&self.time).unwrap().data;
            let end=matches!(message,Message::End);
            self.values.lock().unwrap().push(message);
            if end {return;}
            self.time.incr_cycles(7);
        }
    }
}
fn run(rank:u8,input:Vec<Message>,bounded:bool) -> Vec<Message> {
    let mut builder=ProgramBuilder::default();
    let (tx,rx)=builder.unbounded::<Message>();
    let (out,recv)=if bounded {builder.bounded::<Message>(1)} else {builder.unbounded::<Message>()};
    builder.add_child(GeneratorContext::new(move || Box::new(data_then_end(input).into_iter()),tx));
    builder.add_child(Accum::new(rank,|a,b|Tile{data:a.data+b.data, ..Default::default() },rx,out));
    let values=Arc::new(Mutex::new(Vec::new()));
    builder.add_child(SlowCollector::new(recv,values.clone()));
    assert!(builder.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
    let output=values.lock().unwrap().clone(); output
}
#[test]
fn pending_sum_flushes_on_end_with_hardware_markers_even_under_backpressure() {
    for bounded in [false,true] {for rank in [1,3] {
        assert_eq!(run(rank,vec![tile_msg(3,0,7,false),tile_msg(5,0,9,false),tile_msg(11,0,2,false)],bounded),
            vec![tile_msg(19,rank,0,false),Message::End]);
    }}
}
#[test]
fn empty_stream_forwards_only_end() {
    assert_eq!(run(2,vec![],true),vec![Message::End]);
}
#[test]
fn ordinary_boundary_drain_does_not_duplicate_on_end() {
    assert_eq!(run(2,vec![tile_msg(3,0,0,false),tile_msg(5,4,6,false)],true),
        vec![tile_msg(8,2,6,false),Message::End]);
}
#[test]
fn partial_tail_after_full_group_flushes_once_then_end() {
    assert_eq!(run(2,vec![tile_msg(3,0,0,false),tile_msg(5,2,4,false),tile_msg(7,0,9,false)],true),
        vec![tile_msg(8,0,4,false),tile_msg(7,2,0,false),Message::End]);
}

#[test]
fn pmu_pending_accumulation_replays_before_end_under_backpressure() {
    use compiler::compiler::df::buffer::BufferNode;
    for repeat in [0,1,2] {
        let mut builder=ProgramBuilder::default();
        let (tx,rx)=builder.unbounded::<Message>();
        let (out,recv)=builder.bounded::<Message>(1);
        let (refs,requests)=builder.unbounded::<Message>();
        let input=vec![tile_msg(1,1,1,false),tile_msg(2,2,2,false),
            tile_msg(10,1,6,false),tile_msg(20,2,7,false)];
        builder.add_child(GeneratorContext::new(move || Box::new(data_then_end(input).into_iter()),tx));
        builder.add_child(BufferNode::new(2,rx,out,requests,refs,repeat,None,Some(4),false,false));
        let values=Arc::new(Mutex::new(Vec::new()));
        builder.add_child(SlowCollector::new(recv,values.clone()));
        assert!(builder.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
        let mut expected=Vec::new();
        for i in 0..repeat.max(1) {
            expected.push(tile_msg(11,1,1,false));
            let st=if repeat==0 {3} else if i+1==repeat {4} else {2};
            expected.push(tile_msg(22,st,7,false));
        }
        expected.push(Message::End);
        assert_eq!(*values.lock().unwrap(),expected,"repeat={repeat}");
    }
}
