use compiler::compiler::{
    graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        nodes::Map,
    },
    passes::{
        config_gen::{
            bsv::emit_compute_union,
            config::{opcode_tok, ComputeCfg},
        },
        rewrites::softplus_taylor_pass::SoftplusTaylorPass,
    },
};
use dam::channel::ChannelID;

#[test]
fn exp_remains_one_unary_instruction() {
    let input = ChannelID::new();
    let output = ChannelID::new();
    let func = TypelessFunction {
        operations: vec![(
            Operation::Exp(BaseOp::Variable(0, ValueType::Float)),
            vec![0],
        )],
        n_inputs: 1,
        n_outputs: 1,
    };
    let map = Map::new(vec![input], output, func);
    let graph = SoftplusTaylorPass::run(vec![Box::new(map)]);
    assert_eq!(graph.len(), 1);
    let m = graph[0].as_any().downcast_ref::<Map>().unwrap();
    assert_eq!(m.inputs, [input]);
    assert_eq!(m.output, output);
    let text = emit_compute_union(&ComputeCfg::UnaryMap {
        opc_tok: opcode_tok(&m.func.operations[0].0).into(),
        input_idx: 2,
        output_idx: 3,
        constant: 0.0,
    });
    assert!(text.contains("Tag_UnaryMap UnaryMapConfig { opc: EXP_BF16, input_idx: 2, output_idx: 3, constant: 0 }"), "{text}");
}

#[test]
fn fabric_exp_operates_on_bf16_lanes() {
    use compiler::compiler::elasticy::{
        configs::compute_unary, fabric_builder::string_to_opcode, types::Tile,
    };
    let opcode = string_to_opcode("EXP_BF16");
    for (input, expected) in [
        (0x0000, 0x3f80),
        (0x8000, 0x3f80),
        (0x3f80, 0x402e),
        (0xbf80, 0x3ebc),
        (0x7f80, 0x7f80),
        (0xff80, 0x0000),
        (0xff81, 0x7fc0),
    ] {
        assert_eq!(
            compute_unary(&Tile::from_scalar(input), opcode),
            Tile::from_scalar(expected)
        );
    }
}
