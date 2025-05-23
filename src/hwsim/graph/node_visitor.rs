// node_visitor.rs
use super::nodes::*;

macro_rules! define_visitors {
    ( $( $fn_name:ident => $Node:ident ),* $(,)? ) => {
        $(
            fn $fn_name(&mut self, node: &$Node) {
                self.default(node)
            }
        )*
    };
}

pub trait NodeVisitor {
    // you list exactly the pairs you want:
    define_visitors!(
        visit_accum       => Accum,
        visit_broadcast   => Broadcast,
        visit_bufferize   => Bufferize,
        visit_concatenate => Concatenate,
        visit_enumerate   => Enumerate,
        visit_flatmap     => FlatMap,
        visit_flatten     => Flatten,
        visit_fnblock     => FnBlock,
        visit_map         => Map,
        visit_filter      => Filter,
        visit_partition   => Partition,
        visit_promote     => Promote,
        visit_reassemble  => Reassemble,
        visit_repeat      => Repeat,
        visit_repeat_ref  => RepeatRef,
        visit_repeat_static => RepeatStatic,
        visit_reshape     => Reshape,
        visit_scan        => Scan,
        visit_streamify   => Streamify,
        visit_unzip       => Unzip,
        visit_zip         => Zip,
        visit_parallelize => Parallelize,
    );

    /// fallback if you don’t override a specific visit_* method
    fn default(&mut self, _node: &dyn Node) {}
}
