use std::fs::File;

use dam::{context_tools::*, types::StaticallySized};
// use hop::primitives::tensor::{Buffer, BufferizeError};

use crate::hwsim::scalar::Scalar;

// #[derive(Default, Clone)]
// pub struct TypedTensorOutput<VT>
// where
//     VT: DAMType + StaticallySized,
// {
//     underlying: Option<ndarray::ArcArray<VT, IxDyn>>,
// }

// impl<VT> TypedTensorOutput<VT>
// where
//     VT: DAMType + StaticallySized,
// {
//     pub fn shape(&self) -> Option<Vec<usize>> {
//         match &self.underlying {
//             Some(array) => Some(array.shape().to_vec()),
//             None => None,
//         }
//     }

//     pub fn into1d(&self) -> Array1<VT> {
//         let flat_vec = self.clone().underlying.unwrap().to_owned().into_raw_vec(); // Flatten the array
//         Array1::from_vec(flat_vec)
//     }
// }

/// Converts Stream<A, a> -> Stream<Buffer<A, b>, a - b> by grouping "chunks" of the input stream into buffers.
#[context_macro]
pub struct ToNumpy
{
    rank: usize,
    input: Receiver<Scalar>,
    output_id: usize,
}

impl ToNumpy {
    pub fn new(input: Receiver<Scalar>, rank: usize, output_id: usize) -> Self {
        let new = Self {
            rank,
            input,
            output_id,
            context_info: Default::default(),
        };
        new.input.attach_receiver(&new);
        new
    }
}

impl Context for ToNumpy
{
    fn run(&mut self) {
        loop {
            /*
            match Buffer::from_stream(&self.input, &self.time, self.rank) {
                Ok(buffer) => {
                    let array = buffer.deref().to_owned();
                    let shape: Vec<usize> = array.shape().to_vec();
                    let data: Vec<VT> = array.into_raw_vec();

                    // Save data in .npy
                    let data_file_path = format!("Output_{}.npy", self.output_id);
                    match npyz::to_file_1d(data_file_path.clone(), data) {
                        Ok(_) => {}
                        Err(_) => panic!("Error while writing data to {}", data_file_path),
                    }

                    // save metadata as json file
                    let meta_file_path: String = format!("Output_{}.json", self.output_id);
                    let meta_file = File::create(meta_file_path.clone()).unwrap();
                    match serde_json::to_writer(meta_file, &shape) {
                        Ok(_) => {}
                        Err(_) => panic!("Error while writing metadata to {}", meta_file_path),
                    }
                }
                Err(BufferizeError::Finished) => return,
                Err(err) => {
                    panic!("{:?}", err)
                }
            }
            */
        }
    }
}

#[cfg(test)]
mod tests {
    use dam::{simulation::ProgramBuilder, utility_contexts::*};
    use ndarray::prelude::*;

    use super::ToNumpy;

    #[test]
    fn bufferize_rank_3() {
        let mut ctx = ProgramBuilder::default();
        let arr = ArcArray::from_shape_fn((3, 3, 3), |(i, j, k)| (i + j + k) as u32).into_dyn();
        println!("{:?}", arr);

        todo!()
        /*
        let tensor = Buffer::new(arr);
        let input_stream = tensor.to_elem_iter::<u8>().collect::<Vec<_>>();

        let (snd, rcv) = ctx.unbounded();
        ctx.add_child(GeneratorContext::new(|| input_stream.into_iter(), snd));

        ctx.add_child(ToNumpy::new(rcv, 3, 0));

        ctx.initialize(Default::default())
            .unwrap()
            .run(Default::default());
         */
    }
}
