#[cfg(test)]
mod tests {
    use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder, utility_contexts::BroadcastContext};
    use hop::{hop::{function::{Function, Operation, Value}, graph::{nodes::Node, program_graph::ProgramGraph}}, primitives::elem::Elem};

    use crate::hwsim::passes::{eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower};

    struct AttentionProgramIO {
        in_rcv_1: ChannelID,
        in_rcv_2: ChannelID,
        in_rcv_3: ChannelID,
        out_snd: ChannelID,
    }

    fn build_attention_program() -> (Vec<Box<dyn Node>>, AttentionProgramIO) {
        let mut ctx = ProgramBuilder::default();
        let mut graph = ProgramGraph::new();

        let (in1_snd, in_stream): (Sender<Elem<Value, usize>>, Receiver<Elem<Value, usize>>) = ctx.unbounded();

        let (broadcast1_snd, broadcast1_rcv) = ctx.unbounded();
        let (broadcast2_snd, broadcast2_rcv) = ctx.unbounded();
        
        graph.add_broadcast_node(in_stream, vec![broadcast1_snd, broadcast2_snd]);

        let (bufferize_1_snd, bufferize_1_rcv) = ctx.unbounded();

        let (in2_snd, in2_rcv) = ctx.unbounded();
        let buf_node = graph.add_bufferize_node(in2_rcv, bufferize_1_snd, 1usize);

        let (repeat1_snd, repeat1_rcv) = ctx.unbounded();

        graph.add_repeat_node(bufferize_1_rcv, broadcast1_rcv, repeat1_snd);

        let (flatmap1_read_snd, flatmap1_read_rcv) = ctx.unbounded();
        let (streamify1_snd, streamify1_rcv) = ctx.unbounded();
        let (promote1_snd, promote1_rcv) = ctx.unbounded();
        let (flatmap1_write_snd, flatmap1_write_rcv) = ctx.unbounded();
    
        graph.add_flat_map_node(repeat1_rcv, flatmap1_read_snd, promote1_rcv, flatmap1_write_snd, 2);    
        graph.add_streamify_node(flatmap1_read_rcv, streamify1_snd);
        
        graph.add_promote_node(streamify1_rcv, promote1_snd, 1usize);

        let (broadcast3_snd, broadcast3_rcv) = ctx.unbounded();
        let (broadcast4_snd, broadcast4_rcv) = ctx.unbounded();
        graph.add_broadcast_node(flatmap1_write_rcv, vec![broadcast3_snd, broadcast4_snd]);

        let (repeat2_snd, repeat2_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(broadcast2_rcv, broadcast3_rcv, repeat2_snd);

        let (zip1_snd, zip1_rcv) = ctx.unbounded();
        graph.add_zip_node(repeat2_rcv, broadcast4_rcv, zip1_snd);
        let (map1_snd, map1_rcv) = ctx.unbounded();
        graph.add_map_node(zip1_rcv, map1_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        });

        let (broadcast5_snd, broadcast5_rcv) = ctx.unbounded();
        let (broadcast6_snd, broadcast6_rcv) = ctx.unbounded();
        graph.add_broadcast_node(map1_rcv, vec![broadcast5_snd, broadcast6_snd]);
        
        let (accum1_snd, accum1_rcv) = ctx.unbounded();
        graph.add_accum_node(broadcast5_rcv, accum1_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let (broadcast7_snd, broadcast7_rcv) = ctx.unbounded();
        let (broadcast8_snd, broadcast8_rcv) = ctx.unbounded();
        graph.add_broadcast_node(broadcast6_rcv, vec![broadcast7_snd, broadcast8_snd]);

        let (repeat3_snd, repeat3_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(accum1_rcv, broadcast7_rcv, repeat3_snd);

        let (zip2_snd, zip2_rcv) = ctx.unbounded();
        graph.add_zip_node(broadcast8_rcv, repeat3_rcv, zip2_snd);
        let (map2_snd, map2_rcv) = ctx.unbounded();
        graph.add_map_node(zip2_rcv, map2_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Exp(Box::new(Operation::Sub(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))))), 0),
            ]
        });

        let (broadcast9_snd, broadcast9_rcv) = ctx.unbounded();
        let (broadcast10_snd, broadcast10_rcv) = ctx.unbounded();
        graph.add_broadcast_node(map2_rcv, vec![broadcast9_snd, broadcast10_snd]);

        let (accum2_snd, accum2_rcv) = ctx.unbounded();
        graph.add_accum_node(broadcast9_rcv, accum2_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let (broadcast11_snd, broadcast11_rcv) = ctx.unbounded();
        let (broadcast12_snd, broadcast12_rcv) = ctx.unbounded();
        graph.add_broadcast_node(broadcast10_rcv, vec![broadcast11_snd, broadcast12_snd]);

        let (repeat4_snd, repeat4_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(accum2_rcv, broadcast11_rcv, repeat4_snd);

        let (zip3_snd, zip3_rcv) = ctx.unbounded();
        graph.add_zip_node(broadcast12_rcv, repeat4_rcv, zip3_snd);
        let (map3_snd, map3_rcv) = ctx.unbounded();
        graph.add_map_node(zip3_rcv, map3_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Div(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        });

        let (bufferize2_snd, bufferize2_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(map3_rcv, bufferize2_snd, 1usize);

        let (broadcast13_snd, broadcast13_rcv) = ctx.unbounded();
        let (broadcast14_snd, broadcast14_rcv) = ctx.unbounded();
        graph.add_broadcast_node(bufferize2_rcv, vec![broadcast13_snd, broadcast14_snd]);

        let (in3_snd, in3_rcv) = ctx.unbounded();
        let (bufferize3_snd, bufferize3_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(in3_rcv, bufferize3_snd, 1usize);

        let (repeat5_snd, repeat5_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(bufferize3_rcv, broadcast13_rcv, repeat5_snd);

        let (flatmap2_read_snd, flatmap2_read_rcv) = ctx.unbounded();
        let (streamify2_snd, streamify2_rcv) = ctx.unbounded();
        let (promote2_snd, promote2_rcv) = ctx.unbounded();
        let (flatmap2_write_snd, flatmap2_write_rcv) = ctx.unbounded();

        
        graph.add_flat_map_node(repeat5_rcv, flatmap2_read_snd, promote2_rcv, flatmap2_write_snd, 2usize);
        
        graph.add_streamify_node(flatmap2_read_rcv, streamify2_snd);
        graph.add_promote_node(streamify2_rcv, promote2_snd, 1usize);
        // TODO: connect the output to flatmap2_read_snd

        let (flatmap3_read_snd, flatmap3_read_rcv) = ctx.unbounded();
        let (streamify3_snd, streamify3_rcv) = ctx.unbounded();
        let (promote3_snd, promote3_rcv) = ctx.unbounded();
        let (flatmap3_write_snd, flatmap3_write_rcv) = ctx.unbounded();

        
        graph.add_flat_map_node(broadcast14_rcv, flatmap3_read_snd, promote3_rcv, flatmap3_write_snd, 2usize);
        
        graph.add_streamify_node(flatmap3_read_rcv, streamify3_snd);
        graph.add_promote_node(streamify3_rcv, promote3_snd, 1usize);
        // TODO: connect the output to flatmap3_read_snd

        let (zip4_snd, zip4_rcv) = ctx.unbounded();
        graph.add_zip_node(flatmap2_write_rcv, flatmap3_write_rcv, zip4_snd);
        let (map4_snd, map4_rcv) = ctx.unbounded();
        graph.add_map_node(zip4_rcv, map4_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        });

        let (out_snd, out) = ctx.unbounded();

        graph.add_accum_node(map4_rcv, out_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0)), Box::new(Operation::Variable(1))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let io = AttentionProgramIO {
            in_rcv_1: in1_snd.id(),
            in_rcv_2: in2_snd.id(),
            in_rcv_3: in3_snd.id(),
            out_snd: out.id(),
        };

        (graph.nodes, io)
    }

    #[test]
    fn lower_attention() {
        let mut pgm = ProgramBuilder::default();
        let (nodes, io) = build_attention_program();
        let nodes = EliminateZips::run(nodes);
        let nodes = EliminateStreamify::run(nodes);
        let (nodes, senders, receivers) = hop_lower::Lowered::new(nodes, &mut pgm);
    }
}