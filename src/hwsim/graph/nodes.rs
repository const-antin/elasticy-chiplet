use std::{any::Any, fmt::Debug};

use dam::channel::ChannelID;

use hop::primitives::elem::Elem;
use crate::hwsim::graph::function::TypelessFunction;

use super::{function::Value, node_visitor::NodeVisitor};
use std::sync::atomic::{AtomicUsize, Ordering};

pub type EdgeID = ChannelID;
pub type NodeID = usize;

// Each node has its ID, ID's of cloned nodes are equal.
macro_rules! impl_default_functions {
    () => {
        fn as_any(&self) -> &dyn Any {
            self
        }

        fn as_any_mut(&mut self) -> &mut dyn Any {
            self
        }

        fn get_id(&self) -> NodeID {
            self.id
        }
    };
}

macro_rules! rewrite_vec {
    ($target:expr, $old_source:expr, $new_sources:expr) => {
        {
            let mut success = false;
            $target = $target.iter().flat_map(|&input| {
                if input == $old_source {
                    success = true;
                    $new_sources.clone()
                } else { vec![input] }
            }).collect::<Vec<_>>();
            success
        }
    };
}

macro_rules! rewrite_port {
    ($target:expr, $old_source:expr, $new_sources:expr) => {
        {
            let success = ($target == $old_source);
            if success {
                assert!($new_sources.len() == 1, "Expected exactly one new source, found sources {:?} (len {})", $new_sources, $new_sources.len());
                $target = $new_sources[0];
            }
            success
        }
    };
}

macro_rules! rewrite_optional_port {
    ($target:expr, $old_source:expr, $new_sources:expr) => {
        {
            let success = $target.map_or(false, |t| t == $old_source);
            if success {
                assert!($new_sources.len() == 1);
                $target = Some($new_sources[0]);
            }
            success
        }
    };
}



static GLOBAL_ID_GENERATOR: AtomicUsize = AtomicUsize::new(0);
pub fn next_id() -> NodeID {
    GLOBAL_ID_GENERATOR.fetch_add(1, Ordering::SeqCst)
}

pub trait Node: Any + Debug {
    fn accept(&self, visitor: &mut dyn NodeVisitor);
    fn as_any(&self) -> &dyn Any;
    fn as_any_mut(&mut self) -> &mut dyn Any;
    fn get_inputs(&self) -> Vec<EdgeID>;
    fn get_outputs(&self) -> Vec<EdgeID>;
    fn is_bufferize(&self) -> bool { false }
    fn is_streamify(&self) -> bool { false }
    fn get_rank(&self) -> usize { 0 }
    fn rewrite_source(&mut self, _old_source: EdgeID, _new_sources: Vec<EdgeID>) -> bool{
        todo!("Node {:?} does not support source rewrite", self);
    }
    fn rewrite_target(&mut self, _old_target: EdgeID, _new_targets: Vec<EdgeID>) -> bool {
        todo!("Node {:?} does not support target rewrite", self);
    }
    fn get_id(&self) -> usize;
}

#[derive(Debug, Clone)]
pub struct Accum {
    pub input: Vec<EdgeID>,
    pub output: EdgeID,
    pub fold: TypelessFunction,
    pub init_accum: Vec<Value>,
    pub rank: usize,
    pub id: usize,
}

impl Accum {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, fold: TypelessFunction, init_accum: Vec<Value>, rank: usize) -> Self {
        Self { input, output, fold, init_accum, rank, id: next_id() }
    }
}

impl Node for Accum {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_accum(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Broadcast {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub id: usize,
}

impl Broadcast {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>) -> Self {
        Self { input, outputs, id: next_id()  }
    }
}

impl Node for Broadcast {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_broadcast(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Bufferize {
    pub data_inputs: Vec<EdgeID>,
    pub token_outputs: Vec<EdgeID>,
    pub token_requests: Vec<EdgeID>,
    pub data_outputs: Vec<EdgeID>,
    pub rank: usize,
    pub size: Option<usize>,
    pub id: usize,
}

impl Bufferize {
    pub fn new(input: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self { data_inputs: vec![input], token_outputs: vec![output], 
            token_requests: vec![], data_outputs: vec![], 
            rank: rank, size: None, id: next_id() }
    }

    pub fn new_inlined_streamify(
        inputs: Vec<EdgeID>, 
        token_outputs: Vec<EdgeID>, 
        token_requests: Vec<EdgeID>,
        data_outputs: Vec<EdgeID>,
        rank: usize,
        size: Option<usize>,
    ) -> Self {
        Self { data_inputs: inputs, token_outputs: token_outputs, 
            token_requests, data_outputs, rank, size, id: next_id() }
    }
}

impl Node for Bufferize {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_bufferize(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.data_inputs.iter().cloned().chain(self.token_requests.iter().cloned()).collect()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.token_outputs.iter().cloned().chain(self.data_outputs.iter().cloned()).collect()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        [
            rewrite_vec!(self.data_inputs, old_source, new_sources),
            rewrite_vec!(self.token_requests, old_source, new_sources),
        ].iter().any(|f| *f)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        [
            rewrite_vec!(self.data_outputs, old_target, new_targets),
            rewrite_vec!(self.token_outputs, old_target, new_targets),
        ].iter().any(|f| *f)
    }

    fn is_bufferize(&self) -> bool {
        true
    }

    fn get_rank(&self) -> usize {
        self.rank
    }
}

#[derive(Debug, Clone)]
pub struct Concatenate {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub rank: usize,
    pub id: usize,
}

impl Concatenate {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID, rank: usize) -> Self {
        Self { inputs, output, rank, id: next_id() }
    }
}

impl Node for Concatenate {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_concatenate(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Enumerate {
    pub inputs: Vec<EdgeID>,
    pub output: Vec<EdgeID>,
    pub size: usize,
    pub id: usize,
}

impl Enumerate {
    pub fn new(inputs: Vec<EdgeID>, output: EdgeID, size: usize) -> Self {
        Self { inputs, output: vec![output], size, id: next_id()  }
    }
}

impl Node for Enumerate {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_enumerate(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.output.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        // TODO: This one is special, as we only take in the first input for a rewrite. 
        
        println!("Enumerate rewrite_source called for node {}, old {:?}, new {:?}", self.id, old_source, new_sources);
        /*
        let success = self.inputs[0] == old_source;
        if success {
            self.inputs[0] = new_sources[0];
        }
        success
         */
        let b = rewrite_vec!(self.inputs, old_source, new_sources);
        b
    }
    
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        let b = rewrite_vec!(self.output, old_target, new_targets);
        b
    }

}

#[derive(Debug, Clone, Hash, PartialEq, Eq)]
pub struct FlatMap {
    pub in_stream: Option<EdgeID>,
    pub fn_send: Option<EdgeID>,
    pub fn_rcv: EdgeID,
    pub out_stream: EdgeID,
    pub rank: usize,
    pub id: usize,
}

impl FlatMap {
    pub fn new(in_stream: EdgeID, fn_send: EdgeID, fn_rcv: EdgeID,
        out_stream: EdgeID, rank: usize) -> Self {
        Self { in_stream: Some(in_stream), fn_send: Some(fn_send), 
            fn_rcv, out_stream, rank, id: next_id() }
    }

    pub fn new_no_send(fn_rcv: EdgeID, out_stream: EdgeID, rank: usize) -> Self {
        Self { in_stream: None, fn_send: None, fn_rcv, out_stream, rank, id: next_id() }
    }
}

impl Node for FlatMap {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_flatmap(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        let mut vec = Vec::new();
        if let Some(in_stream) = self.in_stream {
            vec.push(in_stream);
        }
        vec.push(self.fn_rcv);
        vec
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        let mut vec = Vec::new();
        if let Some(fn_send) = self.fn_send {
            vec.push(fn_send);
        }
        vec.push(self.out_stream);
        vec
    }
    
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_optional_port!(self.in_stream, old_source, new_sources) || 
        rewrite_port!(self.fn_rcv, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_optional_port!(self.fn_send, old_target, new_targets) ||
        rewrite_port!(self.out_stream, old_target, new_targets)
    }

}

#[derive(Debug, Clone)]
pub struct Flatten {
    pub input: EdgeID,
    pub output: EdgeID,
    pub sizes: Vec<usize>,
    pub id: usize,
}

impl Flatten {
    pub fn new(input: EdgeID, output: EdgeID, sizes: Vec<usize>) -> Self {
        Self { input, output, sizes, id: next_id() }
    }
}

impl Node for Flatten {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_flatten(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct FnBlock {
    pub input: EdgeID,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub size: usize,
    pub id: usize,
}

impl FnBlock {
    pub fn new(input: EdgeID, output: EdgeID, func: TypelessFunction, size: usize) -> Self {
        Self { input, output, func, size, id: next_id() }
    }
}

impl Node for FnBlock {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_fnblock(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Filter {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub id: usize,
}

impl Filter {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self { inputs: input, output, func, id: next_id()}
    }
}

impl Node for Filter {

    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_filter(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        let mut found = false;

        self.inputs = self.inputs.iter().flat_map(|&input| {
            if input == old_source {
                found = true;
                new_sources.clone()
            } else { vec![input] }
        }).collect();
        return found;
    }
}

#[derive(Debug, Clone)]
pub struct Map {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub id: usize,
}

impl Map {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self { inputs: input, output, func, id: next_id() }
    }
}

impl Node for Map {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_map(self);
    }

    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Parallelize {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub par_factor: usize,
    pub parallelized_dim: usize,
    pub id: usize,
}

impl Parallelize {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>, rank: usize, dim: usize) -> Self {
        Self { input, outputs, par_factor: rank, 
            parallelized_dim: dim, id: next_id() }
    }
}

impl Node for Parallelize {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_parallelize(self);
    }

    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Partition {
    pub input: EdgeID,
    pub sel: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub rank: usize,
    pub id: usize,
}

impl Partition {
    pub fn new(input: EdgeID, sel: EdgeID, outputs: Vec<EdgeID>, rank: usize) -> Self {
        Self { input, sel, outputs, rank, id: next_id() }
    }
}

impl Node for Partition {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_partition(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.sel]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources) || 
        rewrite_port!(self.sel, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.outputs, old_target, new_targets)
    }
}

#[derive(Debug, Clone, Hash, Eq, PartialEq)]
pub struct Promote {
    pub input: EdgeID,
    pub output: EdgeID,
    pub st: usize,
    pub id: usize,
}

impl Promote {
    pub fn new(input: EdgeID, output: EdgeID, st: usize) -> Self {
        Self { input, output, st, id: next_id() }
    }
}

impl Node for Promote {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_promote(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Reassemble {
    pub inputs: Vec<EdgeID>,
    pub sel: EdgeID,
    pub output: EdgeID,
    pub in_stream_rank: usize,
    pub id: usize,
}

impl Reassemble {
    pub fn new(inputs: Vec<EdgeID>, sel: EdgeID, output: EdgeID, in_stream_rank: usize) -> Self {
        Self { inputs, sel, output, in_stream_rank, id: next_id() }
    }
}

impl Node for Reassemble {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_reassemble(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.inputs, old_source, new_sources) || 
        rewrite_port!(self.sel, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Repeat {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
    pub id: usize,
}

impl Repeat {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID) -> Self {
        Self { input, count, output, id: next_id() }
    }
}

impl Node for Repeat {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources) ||
        rewrite_port!(self.count, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

}

#[derive(Debug, Clone)]
pub struct RepeatRef {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
    pub rank: usize,
    pub id: usize,
}

impl RepeatRef {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self { input, count, output, rank, id: next_id() }
    }
}

impl Node for RepeatRef {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat_ref(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources) ||
        rewrite_port!(self.count, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

}

#[derive(Debug, Clone)]
pub struct RepeatStatic {
    pub input: EdgeID,
    pub output: EdgeID,
    pub count: usize,
    pub id: usize,
}

impl RepeatStatic {
    pub fn new(input: EdgeID, count: usize, output: EdgeID) -> Self {
        Self { input, count, output, id: next_id() }
    }
}

impl Node for RepeatStatic {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat_static(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }

}

#[derive(Debug, Clone)]
pub struct Reshape {
    pub input: EdgeID,
    pub output: EdgeID,
    pub split_dims: Vec<usize>,
    pub chunk_sizes: Vec<usize>,
    pub elem: Option<Elem<Value, usize>>,
    pub id: usize,
}

impl Reshape {
    pub fn new(input: EdgeID, output: EdgeID, split_dims: Vec<usize>, chunk_sizes: Vec<usize>, elem: Option<Elem<Value, usize>>) -> Self {
        Self { input, output, split_dims, chunk_sizes, elem, id: next_id() }
    }
}

impl Node for Reshape {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_reshape(self);
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Scan {
    pub input: EdgeID,
    pub output: EdgeID,
    pub scan_fn: TypelessFunction,
    pub init_fn: Option<TypelessFunction>,
    pub rank: usize,
    pub id: usize,
}

impl Scan {
    pub fn new(input: EdgeID, output: EdgeID, scan_fn: TypelessFunction, init_fn: Option<TypelessFunction>, rank: usize) -> Self {
        Self { input, output, scan_fn, init_fn, rank, id: next_id() }
    }
}

impl Node for Scan {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_scan(self);
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }
}

#[derive(Debug, Clone)]
pub struct Streamify {
    pub input: EdgeID,
    pub output: EdgeID,
    pub id: usize,
}

impl Streamify {
    pub fn new(input: EdgeID, output: EdgeID) -> Self {
        Self { input, output, id: next_id() }
    }
}

impl Node for Streamify {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_streamify(self);
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output, old_target, new_targets)
    }


    fn is_streamify(&self) -> bool {
        true   
    }
}

#[derive(Debug, Clone)]
pub struct Unzip {
    pub input: Vec<EdgeID>,
    pub output1: EdgeID,
    pub output2: EdgeID,
    pub id: usize,
}

impl Unzip {
    pub fn new(input: Vec<EdgeID>, output1: EdgeID, output2: EdgeID) -> Self {
        Self { input, output1, output2, id: next_id() }
    }
}

impl Node for Unzip {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_unzip(self);
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output1, self.output2]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.input, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_port!(self.output1, old_target, new_targets) || 
        rewrite_port!(self.output2, old_target, new_targets)
    }

}

#[derive(Debug, Clone)]
pub struct Zip {
    pub input1: EdgeID,
    pub input2: EdgeID,
    pub output: Vec<EdgeID>,
    pub id: usize,
}

impl Zip {
    pub fn new(input1: EdgeID, input2: EdgeID, output: Vec<EdgeID>) -> Self {
        Self { input1, input2, output, id: next_id() }
    }
}

impl Node for Zip {
    impl_default_functions!();

    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_zip(self);
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input1, self.input2]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.output.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) -> bool {
        rewrite_port!(self.input1, old_source, new_sources) || 
        rewrite_port!(self.input2, old_source, new_sources)
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) -> bool {
        rewrite_vec!(self.output, old_target, new_targets)
    }
}