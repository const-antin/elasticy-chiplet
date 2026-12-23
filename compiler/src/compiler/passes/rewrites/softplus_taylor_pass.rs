use crate::compiler::{
    self,
    graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        nodes::{Broadcast, Map, Node},
    },
};
use dam::channel::ChannelID;

/// Only Softplus needs a polynomial. Exp is a native unary opcode.
pub struct SoftplusTaylorPass;

impl SoftplusTaylorPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(m) = node.as_any().downcast_ref::<Map>() {
                if matches!(m.func.operations.first(), Some((Operation::Softplus(_), _))) {
                    new_nodes.extend(Self::make_softplus_taylor(m));
                    continue;
                }
            }
            new_nodes.push(node);
        }
        new_nodes
    }

    /// Second-order Taylor approximation at zero:
    /// softplus(x) ~= ln(2) + x/2 + x*x/8.
    /// This is a local polynomial, not a stable/exact softplus implementation.
    /// Horner form uses four maps and a two-way input broadcast.
    fn make_softplus_taylor(node: &Map) -> Vec<Box<dyn Node>> {
        use compiler::graph::function::Value;
        let mut result: Vec<Box<dyn Node>> = Vec::new();
        let x_poly = ChannelID::new();
        let x_product = ChannelID::new();
        result.push(Box::new(Broadcast {
            routing_anchor: false,
            input: node.inputs[0],
            outputs: vec![x_poly, x_product],
            id: node.id,
            meta: node.meta.clone(),
            tile_size: node.tile_size.clone(),
        }));
        let v = |i| BaseOp::Variable(i, ValueType::Float);
        let constant = |x| BaseOp::Constant(Value::Float(x));
        let scaled = ChannelID::new();
        let shifted = ChannelID::new();
        let product = ChannelID::new();
        for (inputs, output, operation) in [
            (vec![x_poly], scaled, Operation::Mul(v(0), constant(0.125))),
            (vec![scaled], shifted, Operation::Add(v(0), constant(0.5))),
            (
                vec![x_product, shifted],
                product,
                Operation::Mul(v(0), v(1)),
            ),
            (
                vec![product],
                node.output,
                Operation::Add(v(0), constant(std::f32::consts::LN_2)),
            ),
        ] {
            let n_inputs = inputs.len();
            let mut map = Map::new(
                inputs,
                output,
                TypelessFunction {
                    operations: vec![(operation, vec![0])],
                    n_inputs,
                    n_outputs: 1,
                },
            );
            map.meta = node.meta.clone();
            map.tile_size = node.tile_size.clone();
            result.push(Box::new(map));
        }
        result
    }
}
