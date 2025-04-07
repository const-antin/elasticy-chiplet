use std::{any::Any, f32::consts::E, fmt::Debug};

use dam::channel::ChannelID;

use hop::primitives::elem::Elem;
use crate::hwsim::graph::function::TypelessFunction;

use super::{function::Value, node_visitor::NodeVisitor};

pub type EdgeID = ChannelID;

pub trait Node: Any + Debug {
    fn accept(&self, visitor: &mut dyn NodeVisitor);
    fn as_any(&self) -> &dyn Any;
    fn get_inputs(&self) -> Vec<EdgeID>;
    fn get_outputs(&self) -> Vec<EdgeID>;
    fn is_bufferize(&self) -> bool { false }
    fn is_streamify(&self) -> bool { false }
    fn rewrite_source(&mut self, _old_source: EdgeID, _new_sources: Vec<EdgeID>) {
        todo!("Node {:?} does not support source rewrite", self);
    }
    fn rewrite_target(&mut self, _old_target: EdgeID, _new_targets: Vec<EdgeID>) {
        todo!("Node {:?} does not support target rewrite", self);
    }
}

#[derive(Debug, Clone)]
pub struct Accum {
    pub input: Vec<EdgeID>,
    pub output: EdgeID,
    pub fold: TypelessFunction,
    pub init_accum: Vec<Value>,
    pub rank: usize,
}

impl Accum {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, fold: TypelessFunction, init_accum: Vec<Value>, rank: usize) -> Self {
        Self { input, output, fold, init_accum, rank }
    }
}

impl Node for Accum {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_accum(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
    
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        assert!(self.input.len() == 1);
        assert!(self.input[0] == old_source);
        self.input = new_sources;
    }
}

#[derive(Debug, Clone)]
pub struct Broadcast {
    pub input: EdgeID,
    pub outputs: Vec<EdgeID>
}

impl Broadcast {
    pub fn new(input: EdgeID, outputs: Vec<EdgeID>) -> Self {
        Self { input, outputs }
    }
}

impl Node for Broadcast {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_broadcast(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        assert!(self.input == old_source);
        assert!(new_sources.len() == 1);
        self.input = new_sources[0];
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        // Get the index of old_target in self.outputs
        let idx = self.outputs.iter().position(|&x| x == old_target);
        assert!(idx.is_some());
        let idx = idx.unwrap();
        self.outputs.remove(idx);
        self.outputs.extend(new_targets);
    }
}

#[derive(Debug, Clone)]
pub struct Bufferize {
    pub data_input: EdgeID,
    pub token_output: EdgeID,
    pub token_requests: Vec<EdgeID>,
    pub data_outputs: Vec<EdgeID>,
    pub rank: usize,
    pub size: Option<usize>,
}

impl Bufferize {
    pub fn new(input: EdgeID, output: EdgeID, rank: usize) -> Self {
        Self { data_input: input, token_output: output, token_requests: vec![], data_outputs: vec![], rank, size: None }
    }
}

impl Node for Bufferize {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_bufferize(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        std::iter::once(self.data_input).chain(self.token_requests.iter().cloned()).collect()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        std::iter::once(self.token_output).chain(self.data_outputs.iter().cloned()).collect()
    }

    fn is_bufferize(&self) -> bool {
        true
    }
}

#[derive(Debug, Clone)]
pub struct Enumerate {
    pub input: EdgeID,
    pub output: Vec<EdgeID>,
    pub size: usize,
}

impl Enumerate {
    pub fn new(input: EdgeID, output: EdgeID, size: usize) -> Self {
        Self { input, output: vec![output], size }
    }
}

impl Node for Enumerate {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_enumerate(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.output.clone()
    }
    
    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        assert!(self.output.len() == 1);
        assert!(self.output[0] == old_target);
        self.output = new_targets;
    }
}

#[derive(Debug, Clone, Hash, PartialEq, Eq)]
pub struct FlatMap {
    pub in_stream: Option<EdgeID>,
    pub fn_send: Option<EdgeID>,
    pub fn_rcv: EdgeID,
    pub out_stream: EdgeID,
    pub rank: usize,
}

impl FlatMap {
    pub fn new(in_stream: EdgeID, fn_send: EdgeID, fn_rcv: EdgeID, out_stream: EdgeID, rank: usize) -> Self {
        Self { in_stream: Some(in_stream), fn_send: Some(fn_send), fn_rcv, out_stream, rank }
    }
}

impl Node for FlatMap {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_flatmap(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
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
    
    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        assert!(new_sources.len() == 1);
        assert!(self.in_stream.unwrap() == old_source);
        self.in_stream = Some(new_sources[0]);
    }
}

#[derive(Debug, Clone)]
pub struct Flatten {
    pub input: EdgeID,
    pub output: EdgeID,
    pub sizes: Vec<usize>,
}

impl Flatten {
    pub fn new(input: EdgeID, output: EdgeID, sizes: Vec<usize>) -> Self {
        Self { input, output, sizes }
    }
}

impl Node for Flatten {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_flatten(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
}

#[derive(Debug, Clone)]
pub struct FnBlock {
    pub input: EdgeID,
    pub output: EdgeID,
    pub func: TypelessFunction,
    pub size: usize,
}

impl FnBlock {
    pub fn new(input: EdgeID, output: EdgeID, func: TypelessFunction, size: usize) -> Self {
        Self { input, output, func, size }
    }
}

impl Node for FnBlock {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_fnblock(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
}

#[derive(Debug, Clone)]
pub struct Filter {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
}

impl Filter {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self { inputs: input, output, func }
    }
}

impl Node for Filter {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_filter(self);
    }
    
    fn as_any(&self) -> &dyn Any { 
        self
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        let mut found = false;

        self.inputs = self.inputs.iter().flat_map(|&input| {
            if input == old_source {
                found = true;
                new_sources.clone()
            } else { vec![input] }
        }).collect();
        assert!(found);
    }
}

#[derive(Debug, Clone)]
pub struct Map {
    pub inputs: Vec<EdgeID>,
    pub output: EdgeID,
    pub func: TypelessFunction,
}

impl Map {
    pub fn new(input: Vec<EdgeID>, output: EdgeID, func: TypelessFunction) -> Self {
        Self { inputs: input, output, func }
    }
}

impl Node for Map {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_map(self);
    }
    
    fn as_any(&self) -> &dyn Any { 
        self
    }
        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        let mut found = false;

        self.inputs = self.inputs.iter().flat_map(|&input| {
            if input == old_source {
                found = true;
                new_sources.clone()
            } else { vec![input] }
        }).collect();
        assert!(found);
    }
}

#[derive(Debug, Clone)]
pub struct Partition {
    pub input: EdgeID,
    pub sel: EdgeID,
    pub outputs: Vec<EdgeID>,
    pub rank: usize,
}

impl Partition {
    pub fn new(input: EdgeID, sel: EdgeID, outputs: Vec<EdgeID>, rank: usize) -> Self {
        Self { input, sel, outputs, rank }
    }
}

impl Node for Partition {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_partition(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }

        
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.sel]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.outputs.clone()
    }
}

#[derive(Debug, Clone, Hash, Eq, PartialEq)]
pub struct Promote {
    pub input: EdgeID,
    pub output: EdgeID,
    pub st: usize,
}

impl Promote {
    pub fn new(input: EdgeID, output: EdgeID, st: usize) -> Self {
        Self { input, output, st }
    }
}

impl Node for Promote {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_promote(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
}

#[derive(Debug, Clone)]
pub struct Reassemble {
    pub inputs: Vec<EdgeID>,
    pub sel: EdgeID,
    pub output: EdgeID,
    pub in_stream_rank: usize,
}

impl Reassemble {
    pub fn new(inputs: Vec<EdgeID>, sel: EdgeID, output: EdgeID, in_stream_rank: usize) -> Self {
        Self { inputs, sel, output, in_stream_rank }
    }
}

impl Node for Reassemble {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_reassemble(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.inputs.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
}

#[derive(Debug, Clone)]
pub struct Repeat {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
}

impl Repeat {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID) -> Self {
        Self { input, count, output }
    }
}

impl Node for Repeat {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        if self.input == old_source {
            assert!(new_sources.len() == 1);
            self.input = new_sources[0];
        } else if self.count == old_source {
            assert!(new_sources.len() == 1);
            self.count = new_sources[0];
        } else {
            panic!("Invalid source rewrite");
        }
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        assert!(self.output == old_target);
        assert!(new_targets.len() == 1);
        self.output = new_targets[0];
    }
}

#[derive(Debug, Clone)]
pub struct RepeatStatic {
    pub input: EdgeID,
    pub count: usize,
    pub output: EdgeID,
}

impl RepeatStatic {
    pub fn new(input: EdgeID, count: usize, output: EdgeID) -> Self {
        Self { input, count, output }
    }
}

impl Node for RepeatStatic {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat_static(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        if self.input == old_source {
            assert!(new_sources.len() == 1);
            self.input = new_sources[0];
        } else {
            panic!("Invalid source rewrite");
        }
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        assert!(self.output == old_target);
        assert!(new_targets.len() == 1);
        self.output = new_targets[0];
    }
}

#[derive(Debug, Clone)]
pub struct RepeatRef {
    pub input: EdgeID,
    pub count: EdgeID,
    pub output: EdgeID,
}

impl RepeatRef {
    pub fn new(input: EdgeID, count: EdgeID, output: EdgeID) -> Self {
        Self { input, count, output }
    }
}

impl Node for RepeatRef {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_repeat_ref(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input, self.count]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        if self.input == old_source {
            assert!(new_sources.len() == 1);
            self.input = new_sources[0];
        } else if self.count == old_source {
            assert!(new_sources.len() == 1);
            self.count = new_sources[0];
        } else {
            panic!("Invalid source rewrite");
        }
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        if self.output == old_target {
            assert!(new_targets.len() == 1);
            self.output = new_targets[0];
        } else {
            panic!("Invalid target rewrite");
        }
    }
}

#[derive(Debug, Clone)]
pub struct Reshape {
    pub input: EdgeID,
    pub output: EdgeID,
    pub split_dims: Vec<usize>,
    pub chunk_sizes: Vec<usize>,
    pub elem: Option<Elem<Value, usize>>,
}

impl Reshape {
    pub fn new(input: EdgeID, output: EdgeID, split_dims: Vec<usize>, chunk_sizes: Vec<usize>, elem: Option<Elem<Value, usize>>) -> Self {
        Self { input, output, split_dims, chunk_sizes, elem }
    }
}

impl Node for Reshape {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_reshape(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }
}

#[derive(Debug, Clone)]
pub struct Scan {
    pub input: EdgeID,
    pub output: EdgeID,
    pub func1: TypelessFunction,
    pub func2: TypelessFunction,
    pub size: usize,
}

impl Scan {
    pub fn new(input: EdgeID, output: EdgeID, func1: TypelessFunction, func2: TypelessFunction, size: usize) -> Self {
        Self { input, output, func1, func2, size }
    }
}

impl Node for Scan {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_scan(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        assert!(new_sources.len() == 1);
        assert!(self.input == old_source);
        self.input = new_sources[0];
    }
}

#[derive(Debug, Clone)]
pub struct Streamify {
    pub input: EdgeID,
    pub output: EdgeID,
}

impl Streamify {
    pub fn new(input: EdgeID, output: EdgeID) -> Self {
        Self { input, output }
    }
}

impl Node for Streamify {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_streamify(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
    
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output]
    }

    fn rewrite_source(&mut self, old_source: EdgeID, new_sources: Vec<EdgeID>) {
        assert!(self.input == old_source);
        assert!(new_sources.len() == 1);
        self.input = new_sources[0];
    }

    fn rewrite_target(&mut self, old_target: EdgeID, new_targets: Vec<EdgeID>) {
        assert!(self.output == old_target);
        assert!(new_targets.len() == 1);
        self.output = new_targets[0];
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
}

impl Unzip {
    pub fn new(input: Vec<EdgeID>, output1: EdgeID, output2: EdgeID) -> Self {
        Self { input, output1, output2 }
    }
}

impl Node for Unzip {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_unzip(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }

        
    fn get_inputs(&self) -> Vec<EdgeID> {
        self.input.clone()
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        vec![self.output1, self.output2]
    }
}

#[derive(Debug, Clone)]
pub struct Zip {
    pub input1: EdgeID,
    pub input2: EdgeID,
    pub output: Vec<EdgeID>,
}

impl Zip {
    pub fn new(input1: EdgeID, input2: EdgeID, output: Vec<EdgeID>) -> Self {
        Self { input1, input2, output }
    }
}

impl Node for Zip {
    fn accept(&self, visitor: &mut dyn NodeVisitor) {
        visitor.visit_zip(self);
    }
    
    fn as_any(&self) -> &dyn Any {
        self
    }
   
    fn get_inputs(&self) -> Vec<EdgeID> {
        vec![self.input1, self.input2]
    }
    
    fn get_outputs(&self) -> Vec<EdgeID> {
        self.output.clone()
    }
}
