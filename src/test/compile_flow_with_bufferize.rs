#[cfg(test)]
mod tests {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, GeneratorContext}};
    use crate::hwsim::{passes::{eliminate_zip::EliminateZips, hop_lower::Lowered}, scalar::Scalar, types::ScalarVec};
    use hop::{hop::{function::{Function, Operation, Value}, graph::program_graph::ProgramGraph}, primitives::elem::Elem};

    #[test]
    fn hop_lower_test() {
        /* Build hop Program */
        let mut ctx = ProgramBuilder::default();
        let mut pgm = ProgramGraph::new();

        // A = [[0..10]]
        // B = Bufferize(A, 0) -> [&ref Buffer(0..10)]
        // C = RepeatN(B, 2) -> [&ref Buffer(0..10), &ref Buffer(0..10)]
        // D = streamify(C) -> [[0..10], [0..10]]
        // E = accumulate(D) -> [45, 45]

        let (gen_a, in_b) = ctx.unbounded();
        let (gen_rpt, in_rpt) = ctx.unbounded();
        let (out_b, in_c) = ctx.unbounded();
        let (out_c, in_d) = ctx.unbounded();
        let (out_d, in_e) = ctx.unbounded();
        let (out_e, _) = ctx.unbounded();

        ctx.add_child(GeneratorContext::new( || {
                (0..10)
                    .map(|x| Elem::Val(Value::Int(x)))
                    .chain(std::iter::once(Elem::Stop(1usize)))
            },
            gen_a,
        ));

        ctx.add_child(GeneratorContext::new( || {
            (2..3)
                .map(|x| Elem::Val(Value::Int(x)))
                .chain(std::iter::once(Elem::Stop(1usize)))
        },
        gen_rpt,
        ));

        let add = Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        };

        let init = Function::<0, 1> {
            operations: vec![
                (Operation::Constant(Value::Int(0)), 0),
            ]
        };

        let _buffer_node = pgm.add_bufferize_node(in_b, out_b, 0usize);
        let _repeat_node = pgm.add_repeat_node(in_c, in_rpt, out_c);
        let _streamify_node = pgm.add_streamify_node(in_d, out_d);
        let _accumulate_node = pgm.add_accum_node::<usize>(in_e, out_e, add, init, 0usize);

        /* Start compilation process */
        let nodes = pgm.nodes;
        let nodes = EliminateZips::run(nodes);

        /* Simulate lowered program */

        let (lowered, senders, receivers) = Lowered::new(nodes, &mut ctx);

        assert!(senders.len() == 1);
        assert!(receivers.len() == 1);

        let sender = senders.into_iter().next().unwrap().1;
        let receiver = receivers.into_iter().next().unwrap().1;

        let gen = GeneratorContext::new(
            || {
                (0..10).map(|x| ScalarVec {
                    data: vec![Scalar::I32(x)],
                })
            },
            sender,
        );
        ctx.add_child(gen);

        let checker = CheckerContext::new(||{
            [45, 45].iter().map(|x| ScalarVec {
                data: vec![Scalar::I32(*x)],
            })
        }, receiver);
        ctx.add_child(checker);

        for pcu in lowered.pcus {
            ctx.add_child(pcu);
        }

        for pmu in lowered.pmus {
            ctx.add_child(pmu);
        }

        let executed = ctx
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());
        executed.dump_failures();
        assert!(executed.passed());

    }
}