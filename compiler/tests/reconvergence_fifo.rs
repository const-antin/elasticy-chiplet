//! A short bypass must absorb a whole input while the other branch reduces it.
//! Run each case in a child so the expected bounded-channel deadlock cannot hang
//! the test runner. The progress file proves the deadlock occurred after input
//! admission, rather than during child startup.
use dam::{channel::Receiver, context::Context, simulation::{ProgramBuilder,RunOptions},
    structures::ContextInfo, utility_contexts::GeneratorContext};
use compiler::compiler::df::{data::Message, operators::{Broadcast,Passthrough},
    test_utils::test_utils::{data_then_end,tile_msg}};
use std::{path::PathBuf,process::{Command,Stdio},time::{Duration,Instant}};

#[dam::dam_macros::context_macro]
struct WholeInputThenJoin { long:Receiver<Message>, direct:Receiver<Message>, progress:PathBuf }
impl WholeInputThenJoin {
    fn new(long:Receiver<Message>,direct:Receiver<Message>,progress:PathBuf)->Self {
        let s=Self{long,direct,progress,context_info:ContextInfo::default()};
        s.long.attach_receiver(&s);s.direct.attach_receiver(&s);s
    }
}
impl Context for WholeInputThenJoin {
    fn init(&mut self){}
    fn run(&mut self){
        let mut values=Vec::new();
        loop {
            let m=self.long.dequeue(&self.time).unwrap().data;
            values.push(m);std::fs::write(&self.progress,values.len().to_string()).unwrap();
            if matches!(m,Message::End){break}
        }
        assert_eq!(values.len(),97);
        for expected in values {assert_eq!(self.direct.dequeue(&self.time).unwrap().data,expected);}
        std::fs::write(&self.progress,"complete").unwrap();
    }
}
#[test]
fn reconvergence_child(){
    let Ok(mode)=std::env::var("RECONVERGENCE_CASE") else {return};
    let progress=PathBuf::from(std::env::var("RECONVERGENCE_PROGRESS").unwrap());
    let depth=if mode=="deep" {4096}else{2};
    let mut b=ProgramBuilder::default();
    let (src,input)=b.bounded(depth);let (long_send,long)=b.bounded(depth);
    let (short_send,short)=b.bounded(depth);
    let values=(0..96).map(|i|tile_msg(i,if i==95{4}else{0},3,false)).collect();
    b.add_child(GeneratorContext::new(move||Box::new(data_then_end(values).into_iter()),src));
    b.add_child(Broadcast::new(vec![true,true],input,vec![long_send,short_send]));
    let direct=if mode=="fifo"{
        // Same passthrough structure as prepack lowering, with exactly the
        // required payload capacity rather than the default 65,535 slots.
        let (stored,replay)=b.bounded(96);let (out,recv)=b.bounded(2);
        b.add_child(Passthrough::new(short,stored));
        b.add_child(Passthrough::new(replay,out));recv
    }else{short};
    b.add_child(WholeInputThenJoin::new(long,direct,progress));
    assert!(b.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
}
#[test]
fn shallow_reconvergence_requires_fifo_while_deep_channels_hide_it(){
    for mode in ["shallow","fifo","deep"]{
        let p=std::env::temp_dir().join(format!("reconvergence-{}-{mode}",std::process::id()));
        let _=std::fs::remove_file(&p);
        let mut child=Command::new(std::env::current_exe().unwrap()).args(["--exact","reconvergence_child","--nocapture"])
            .env("RECONVERGENCE_CASE",mode).env("RECONVERGENCE_PROGRESS",&p)
            .stdout(Stdio::null()).stderr(Stdio::null()).spawn().unwrap();
        let start=Instant::now();let mut status=None;
        while start.elapsed()<Duration::from_secs(3){
            if let Some(s)=child.try_wait().unwrap(){status=Some(s);break}
            std::thread::sleep(Duration::from_millis(20));
        }
        let progress=std::fs::read_to_string(&p).unwrap_or_default();
        if mode=="shallow" {
            if status.is_none(){child.kill().unwrap();child.wait().unwrap();}
            assert!(status.is_none(),"shallow case unexpectedly finished: {status:?}");
            let n:usize=progress.parse().expect("child must have admitted input");
            assert!(n>0 && n<96,"expected blocked partial prefix, got{n}");
        }else{
            if status.is_none(){child.kill().unwrap();child.wait().unwrap();}
            assert!(status.is_some_and(|s|s.success()),"{mode} failed: {progress}");
            assert_eq!(progress,"complete");
        }
        let _=std::fs::remove_file(&p);
    }
}
