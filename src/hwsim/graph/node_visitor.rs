// node_visitor.rs
use super::nodes::*;

pub trait NodeVisitor {
    fn visit_accum(&mut self, node: &Accum) { self.default(node) }
    fn visit_broadcast(&mut self, node: &Broadcast) { self.default(node) }
    fn visit_bufferize(&mut self, node: &Bufferize) { self.default(node) }
    fn visit_concatenate(&mut self, node: &Concatenate) { self.default(node) }
    fn visit_enumerate(&mut self, node: &Enumerate) { self.default(node) }
    fn visit_flatmap(&mut self, node: &FlatMap) { self.default(node) }
    fn visit_flatten(&mut self, node: &Flatten) { self.default(node) }
    fn visit_fnblock(&mut self, node: &FnBlock) { self.default(node) }
    fn visit_map(&mut self, node: &Map) { self.default(node) }
    fn visit_filter(&mut self, node: &Filter) { self.default(node) }
    fn visit_partition(&mut self, node: &Partition) { self.default(node) }
    fn visit_promote(&mut self, node: &Promote) { self.default(node) }
    fn visit_reassemble(&mut self, node: &Reassemble) { self.default(node) }
    fn visit_repeat(&mut self, node: &Repeat) { self.default(node) }
    fn visit_repeat_ref(&mut self, node: &RepeatRef) { self.default(node) }
    fn visit_repeat_static(&mut self, node: &RepeatStatic) { self.default(node) }
    fn visit_reshape(&mut self, node: &Reshape) { self.default(node) }
    fn visit_scan(&mut self, node: &Scan) { self.default(node) }
    fn visit_streamify(&mut self, node: &Streamify) { self.default(node) }
    fn visit_unzip(&mut self, node: &Unzip) { self.default(node) }
    fn visit_zip(&mut self, node: &Zip) { self.default(node) }
    fn default(&mut self, _node: &dyn Node) {}


    fn visit_parallelize(&mut self, node: &Parallelize) { self.default(node) }
}
