use std::panic;

use dam::{channel::{Receiver, Sender}, context::Context, types::{DAMType, StaticallySized}, utility_contexts::BroadcastContext};
use hop::hop::{fnblock, functions::streamify::streamify, promote, reassemble::{self}, reshape};
use hop::primitives::{elem::Elem, select::SelectAdapter, tensor::Buffer};

use hop::hop::{filter, accum, bufferize, enumerate, flatmap, flatten, map, partition, repeat, scan, unzip, zip};

use super::{function::{Function, StaticArray, Value}, nodes::*};

pub struct ProgramGraph {
    pub nodes: Vec<Box<dyn Node>>,
}

impl ProgramGraph {
    pub fn new() -> Self {
        Self {
            nodes: Vec::new()
        }
    }

    pub fn add_accum_node<ST>(
        &mut self,
        input: Receiver<Elem<Value, ST>>,
        output: Sender<Elem<Value, ST>>,
        fold: Function<2, 1>,
        init_accum: Function<0, 1>,
        rank: usize,
    ) -> accum::Accum<
        Value, Value,
        ST, 
        impl Fn(Value, Value) -> Value,
        impl Fn() -> Value>
    where 
    ST: DAMType + From<usize> + Into<usize>
    {
        self.nodes.push(Box::new(Accum::new(vec![input.id()], output.id(), fold.get_typeless_function(), init_accum.eval(&StaticArray::default()).data.to_vec(), rank)));

        let fold_fn = move |v1, v2 | fold.eval(&StaticArray { data: [v1, v2] }).data[0].clone();
        let init_fn = move || init_accum.eval(&StaticArray::default()).data[0].clone();

        accum::Accum::new(input, output, fold_fn, init_fn, rank)
    }

    pub fn add_broadcast_node<VT: DAMType, ST: DAMType>(
        &mut self,
        input: Receiver<Elem<VT, ST>>,
        outputs: Vec<Sender<Elem<VT, ST>>>,
    ) -> BroadcastContext<Elem<VT, ST>> {
        self.nodes.push(Box::new(Broadcast::new(input.id(), outputs.iter().map(|x| x.id()).collect())));
        let mut bc = BroadcastContext::new(input);
        for output in outputs {
            bc.add_target(output);
        }
        bc
    }

    pub fn add_bufferize_node<VT, ST>(
        &mut self,
        input: Receiver<Elem<VT, ST>>,
        output: Sender<Elem<Buffer<VT>, ST>>,
        rank: usize,
    ) -> bufferize::Bufferize<VT, ST> where
        VT: DAMType + StaticallySized,
        ST: DAMType + StaticallySized + TryFrom<usize>,
        usize: From<ST>,
    {
        let buf = Box::new(Bufferize::new(input.id(), output.id(), rank));
        self.nodes.push(buf);
        bufferize::Bufferize::new(input, output, rank)
    }

    pub fn add_filter_node<ST: DAMType + StaticallySized>(
            &mut self, 
            in_stream: Receiver<Elem<Value, ST>>,
            out_stream: Sender<Elem<Value, ST>>,
            filter_fn: Function<1, 1>)
            -> filter::Filter<Value, ST, impl Fn(Value) -> i32>
                 {
                    self.nodes.push(Box::new(Filter::new(vec![in_stream.id()], out_stream.id(), filter_fn.get_typeless_function())));
                    let filter_fn = move |v1: Value| {
                        let result = filter_fn.eval(&StaticArray { data: [v1] }).data[0].clone();
                        
                        // Extract i32 from Value safely
                        match result {
                            Value::Int(i) => i,      // Use the i32 directly
                            Value::UInt(u) => u as i32, // Convert u32 to i32
                            Value::Float(f) => f as i32, // Convert f32 to i32
                        }
                    };

                    let node = filter::Filter::new(in_stream, out_stream, filter_fn);
                    node
    }

    pub fn add_enumerate_node(
        &mut self,
        in_stream: Receiver<Elem<Value, usize>>,
        out_stream: Sender<Elem<(Value, Value), usize>>,
        rank: usize,
    ) -> enumerate::Enumerate<Value, Value, usize> {
        self.nodes.push(Box::new(Enumerate::new(in_stream.id(), out_stream.id(), rank)));
        enumerate::Enumerate::new(in_stream, out_stream, rank)
    }
    
    pub fn add_flat_map_node<AT: DAMType, BT: DAMType, ST: DAMType>(
        &mut self,
        in_stream: Receiver<Elem<AT, ST>>, // Stream<A, a>: Input stream of Flatmap
        fn_snd: Sender<Elem<AT, ST>>,
        fn_rcv: Receiver<Elem<BT, ST>>,
        out_stream: Sender<Elem<BT, ST>>, // Stream<B, a+b-1>: Output stream of Flatmap
        flatmap_rank: ST,
    ) -> flatmap::Flatmap<AT, BT, ST> where
        ST: DAMType + From<usize> + Into<usize>,
    {
        self.nodes.push(Box::new(FlatMap::new(in_stream.id(), fn_snd.id(), fn_rcv.id(), out_stream.id(), flatmap_rank.clone().into())));
        flatmap::Flatmap::new(in_stream, fn_snd, fn_rcv, out_stream, flatmap_rank)
    }

    pub fn add_flatten_node<InputType: DAMType, StopType: DAMType>(
        &mut self,
        input: Receiver<Elem<InputType, StopType>>,
        output: Sender<Elem<InputType, StopType>>,
        flatten_dims: Vec<StopType>,
    ) -> flatten::Flatten<InputType, StopType>
    where
        StopType: Into<usize> + From<usize> + PartialEq,
    {
        self.nodes.push(Box::new(Flatten::new(input.id(), output.id(), flatten_dims.clone().into_iter().map(|x| x.into()).collect())));
        flatten::Flatten::new(input, output, flatten_dims)
    }

    /*
    pub fn add_fn_block_node<
        AT: DAMType + StaticallySized,
        BT: DAMType + StaticallySized,
        ST: DAMType + StaticallySized + TryFrom<usize> + Into<usize>,
        const F_IN: usize, const F_OUT: usize,
        Function<I_IN, I_OUT>,
    >(
        &mut self,
        in_stream: Receiver<Elem<AT, ST>>,
        out_stream: Sender<Elem<BT, ST>>,
        flatmap_fn: FType,
        fn_block_rank: ST,
    ) -> fnblock::FnBlock<AT, BT, ST, FType, IType>
    where
        IType: Iterator<Item = Elem<BT, ST>>,
        FType: Fn(AT) -> IType + Send + Sync,
        fnblock::FnBlock<AT, BT, ST, FType, IType>: Context,
    {
        self.nodes.push(Box::new(FnBlock::<IN, OUT>::new(in_stream.id(), out_stream.id(), flatmap_fn.clone(), fn_block_rank.clone().into())));
        fnblock::FnBlock::new(in_stream, out_stream, flatmap_fn, fn_block_rank)
    }
     */

    pub fn add_map_node<AT, BT, ST: DAMType + StaticallySized>(
            &mut self, 
            in_stream: Receiver<Elem<(Value, Value), ST>>,
            out_stream: Sender<Elem<Value, ST>>,
            map_fn: Function<2, 1>)
            -> map::Map<(Value, Value), Value, ST, impl Fn((Value, Value)) -> Value>
                 {
                    self.nodes.push(Box::new(Map::new(vec![in_stream.id()], out_stream.id(), map_fn.get_typeless_function())));

                    let map_fn = move |(v1, v2) | map_fn.eval(&StaticArray { data: [v1, v2] }).data[0].clone();

                    let node = map::Map::new(in_stream, out_stream, map_fn);
                    node
    }

    pub fn add_map_node2<AT, BT, ST: DAMType + StaticallySized>(
            &mut self, 
            in_stream: Receiver<Elem<Value, ST>>,
            out_stream: Sender<Elem<Value, ST>>,
            map_fn: Function<1, 1>)
            -> map::Map<Value, Value, ST, impl Fn(Value) -> Value>
                 {
                    self.nodes.push(Box::new(Map::new(vec![in_stream.id()], out_stream.id(), map_fn.get_typeless_function())));

                    let map_fn = move |v1 | map_fn.eval(&StaticArray { data: [v1] }).data[0].clone();

                    let node = map::Map::new(in_stream, out_stream, map_fn);
                    node
    }

    pub fn add_flat_partition_node<AT: DAMType, SELT: DAMType, ST: DAMType + Into<usize>>(
        &mut self,
        in_stream: Receiver<Elem<AT, ST>>,
        sel_stream: Receiver<Elem<SELT, ST>>,
        out_stream: Vec<Sender<Elem<AT, ST>>>,
        partition_rank: ST,
    ) -> partition::FlatPartition<AT, ST, SELT>
    where
        partition::FlatPartition<AT, ST, SELT>: Context,
    {
        self.nodes.push(Box::new(Partition::new(in_stream.id(), sel_stream.id(), out_stream.iter().map(|x| x.id()).collect(), partition_rank.clone().into())));
        let node = partition::FlatPartition::<AT, ST, SELT>::new(in_stream, sel_stream, out_stream, partition_rank);
        node
    } 

    
    pub fn add_promote_node<AT: DAMType, ST: DAMType + 'static>(
        &mut self,
        in_stream: Receiver<Elem<AT, ST>>,
        out_stream: Sender<Elem<AT, ST>>,
        promote_rank: ST,
    ) -> promote::Promote<AT, ST>
    where
        ST: TryInto<usize> + TryFrom<usize> + Clone,
    {
        self.nodes.push(Box::new(Promote::new(in_stream.id(), out_stream.id(), promote_rank.clone().try_into().unwrap_or_else(|_| panic!("Error converting ST into usize!")))));
        promote::Promote::new(in_stream, out_stream, promote_rank)
    }
    
    pub fn add_reassemble_node<AT: DAMType, SELT: DAMType + SelectAdapter, ST: DAMType + StaticallySized + From<usize> + TryInto<usize> + 'static>(
        &mut self,
        in_stream: Vec<Receiver<Elem<AT, ST>>>,
        sel_stream: Receiver<Elem<SELT, ST>>,
        out_stream: Sender<Elem<AT, ST>>,
        in_stream_rank: ST,
    ) -> reassemble::FlatReassemble<AT, ST, SELT>
    {
        self.nodes.push(Box::new(Reassemble::new(in_stream.iter().map(|x| x.id()).collect(), sel_stream.id(), out_stream.id(), in_stream_rank.clone().try_into().unwrap_or_else(|_| panic!("Error converting ST into usize!")))));
        reassemble::FlatReassemble::new(in_stream, sel_stream, out_stream, in_stream_rank)
    }

    pub fn add_repeat_node<InputType: DAMType, StopType: DAMType, IndexType: DAMType>(
        &mut self,
        in_stream: Receiver<Elem<InputType, StopType>>,
        count_stream: Receiver<Elem<IndexType, StopType>>,
        out_stream: Sender<Elem<InputType, StopType>>,
    ) -> repeat::RepeatN<InputType, StopType, IndexType>
    where 
        StopType: TryFrom<usize> + TryInto<usize>,
        IndexType: TryFrom<usize> + TryInto<usize>,
    {
        self.nodes.push(Box::new(Repeat::new(in_stream.id(), count_stream.id(), out_stream.id())));
        repeat::RepeatN::new(in_stream, count_stream, out_stream)
    }

    pub fn add_repeat_static_node<InputType: DAMType, StopType: DAMType, IndexType: DAMType>(
        &mut self,
        in_stream: Receiver<Elem<InputType, StopType>>,
        count_stream: usize,
        out_stream: Sender<Elem<InputType, StopType>>,
    ) -> repeat::RepeatStatic<InputType, StopType>
    where 
        StopType: TryFrom<usize> + TryInto<usize>,
        IndexType: TryFrom<usize> + TryInto<usize>,
    {
        self.nodes.push(Box::new(RepeatStatic::new(in_stream.id(), count_stream, out_stream.id())));
        repeat::RepeatStatic::new(in_stream, count_stream, out_stream)
    }

    pub fn add_repeat_ref_node<InputType: DAMType, IndexType: DAMType + Clone, StopType: DAMType>(
        &mut self,
        in_stream: Receiver<Elem<InputType, StopType>>,
        count_stream: Receiver<Elem<IndexType, StopType>>,
        out_stream: Sender<Elem<InputType, StopType>>,
    ) -> repeat::RepeatRef<InputType, IndexType, StopType>
    where
        InputType: StaticallySized,
        StopType: StaticallySized + TryFrom<usize> + TryInto<usize>,
        IndexType: StaticallySized
    {
        self.nodes.push(Box::new(RepeatRef::new(in_stream.id(), count_stream.id(), out_stream.id())));
        repeat::RepeatRef::new(in_stream, count_stream, out_stream)
    }

    pub fn add_reshape_node<ST: DAMType + PartialEq + From<usize> + Into<usize> + 'static>(
        &mut self,
        in_stream: Receiver<Elem<Value, ST>>,
        out_stream: Sender<Elem<Value, ST>>,
        split_dims: Vec<ST>,
        chunk_sizes: Vec<ST>,
        pad_val: Option<Elem<Value, ST>>,
    ) 
    {
        let split_dims_usize = split_dims.iter().map(|s| {
            let s = s.clone();
            s.into()
        }).collect();

        let chunk_sizes_usize = chunk_sizes.iter().map(|s| {
            let s = s.clone();
            s.into()
        }).collect();
        
        self.nodes.push(Box::new(Reshape::new(in_stream.id(), out_stream.id(), split_dims_usize, chunk_sizes_usize, pad_val.clone().map(|x| {
            match x {
                Elem::Val(v) => Elem::Val::<Value, usize>(v),
                Elem::Stop(s) => Elem::Stop::<Value, usize>(s.into())
            }
        }))));
        
        reshape::Reshape::new(in_stream, out_stream, split_dims, chunk_sizes, pad_val);
    }

    pub fn add_scan_node<InputType: DAMType, OutputType: DAMType, StopType: DAMType + TryFrom<usize> + Into<usize>, const FOLD_IN: usize, const FOLD_OUT: usize, const INIT_IN: usize, const INIT_OUT: usize>(
        &mut self,
        input: Receiver<Elem<Value, StopType>>,
        output: Sender<Elem<Value, StopType>>,
        fold: Function<2, FOLD_OUT>,
        init_accum: Function<0, INIT_OUT>,
        rank: usize
    ) -> scan::Scan<Value, Value, StopType, impl Fn(Value, Value) -> Value, impl Fn() -> Value>
    {
        self.nodes.push(Box::new(Scan::new(input.id(), output.id(), fold.get_typeless_function(), init_accum.get_typeless_function(), rank)));

        let fold_fn = move |v1, v2 | fold.eval(&StaticArray { data: [v1, v2] }).data[0].clone();
        let init_fn = move | | init_accum.eval(&StaticArray { data: [] }).data[0].clone();

        scan::Scan::new(input, output, fold_fn, init_fn, rank)
    }

    pub fn add_streamify_node<ST: DAMType + TryFrom<usize> + TryInto<usize> + StaticallySized>(
            &mut self,
            input: Receiver<Elem<Buffer<Value>, ST>>,
            output: Sender<Elem<Value, ST>>
    )  {
        self.nodes.push(Box::new(Streamify::new(input.id(), output.id())));
        fnblock::FnBlock::new(input, output, streamify, 1usize.try_into().unwrap_or_else(|_| panic!("Error converting usize into ST!")));
    }

    pub fn add_unzip_node<
        AT: DAMType + StaticallySized,
        BT: DAMType + StaticallySized, 
        ST: DAMType + StaticallySized
    >(
        &mut self,
        in_stream: Receiver<Elem<(AT, BT), ST>>,
        out_stream1: Sender<Elem<AT, ST>>,
        out_stream2: Sender<Elem<BT, ST>>,
    ) -> unzip::UnZip<AT, BT, ST>
    where
        unzip::UnZip<AT, BT, ST>: Context,
    {
        self.nodes.push(Box::new(Unzip::new(vec![in_stream.id()], out_stream1.id(), out_stream2.id())));
        unzip::UnZip::new(in_stream, out_stream1, out_stream2)
    }

    pub fn add_zip_node<AT: DAMType + StaticallySized, BT: DAMType + StaticallySized, ST: DAMType + StaticallySized>(
        &mut self,
        in_stream1: Receiver<Elem<AT, ST>>,
        in_stream2: Receiver<Elem<BT, ST>>,
        out_stream: Sender<Elem<(AT, BT), ST>>,
    ) -> zip::Zip<AT, BT, ST>
    where
        zip::Zip<AT, BT, ST>: Context,
    {   
        self.nodes.push(Box::new(Zip::new(in_stream1.id(), in_stream2.id(), vec![out_stream.id()])));
        zip::Zip::new(in_stream1, in_stream2, out_stream)
    }
}

#[cfg(test)]
mod tests {
    use dam::{simulation::ProgramBuilder, utility_contexts::{CheckerContext, GeneratorContext}};

    use hop::primitives::elem::Elem;

    use crate::hwsim::graph::{function::{Function, Operation, Value, ValueType}, program_graph::ProgramGraph};

    #[test]
    fn basic_test() {
        let mut ctx = ProgramBuilder::default();
    
        let (in0_snd, in0_rcv) = ctx.unbounded();
        let (in1_snd, in1_rcv) = ctx.unbounded();
        let (mid_snd, mid_rcv) = ctx.unbounded();
        let (out_snd, out_rcv) = ctx.unbounded();
    
        let mut pgm = ProgramGraph::new();
    
        ctx.add_child(GeneratorContext::new(
            || {
                (0..100024i32)
                    .map(|x| Elem::Val(Value::Int(x)))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            in0_snd,
        ));

        ctx.add_child(GeneratorContext::new(
            || {
                (0..100024i32)
                    .map(|x| Elem::Val(Value::Int(x)))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            in1_snd,
        ));

        ctx.add_child(CheckerContext::new(
            || {
                (10..100034i32)
                    .map(|x| Elem::Val(Value::Int(2*x)))
                    .chain(std::iter::once(Elem::Stop(1)))
            },
            out_rcv,
        ));

        let add = Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0, ValueType::Int)), Box::new(Operation::Variable(1, ValueType::Int))), 0),
            ]
        };
    
        let _zip_node = pgm.add_zip_node(in0_rcv, in1_rcv, mid_snd);
        let map_node = pgm.add_map_node::<(Value, Value), Value, i32>(mid_rcv, out_snd, add);
        ctx.add_child(map_node); 
    
        /*
        ctx.initialize(Default::default())
            .unwrap()
            .run(Default::default());
         */
    
        dbg!(pgm.nodes);
    }
}