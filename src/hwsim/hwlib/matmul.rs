/* Matmul engine with II=1.
 */

use dam::{channel::{Receiver, Sender}, context::Context, dam_macros::context_macro, structures::ContextInfo};

use crate::hwsim::{scalar::Scalar, types::{ChannelMessage, Data}};

struct MMUHwConfig {
    n: usize
}

#[context_macro]
pub struct MMU {
    config: MMUHwConfig,
    input_a: Receiver<ChannelMessage>,
    input_b: Receiver<ChannelMessage>,
    output: Sender<ChannelMessage>,
}

impl MMU {
    pub fn new(n: usize, input_a: Receiver<ChannelMessage>, input_b: Receiver<ChannelMessage>, output: Sender<ChannelMessage>) -> Self {
        let mmu = Self {
            config: MMUHwConfig { n },
            input_a,
            input_b,
            output,
            context_info: ContextInfo::default(),
        };
        mmu.input_a.attach_receiver(&mmu);
        mmu.input_b.attach_receiver(&mmu);
        mmu.output.attach_sender(&mmu);
        mmu
    }
}

impl Context for MMU {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let a = self.input_a.peek_next(&self.time);
            let b = self.input_b.peek_next(&self.time);

            if a.is_err() || b.is_err() {
                // If either input is empty, we stop processing
                if a.is_err() && b.is_err() {
                    break; // Both inputs are empty, exit the loop
                }
            }

            match (a.unwrap().data, b.unwrap().data) {
                (ChannelMessage::Data(Data::Tile(tile_a), token_a), ChannelMessage::Data(Data::Tile(tile_b), token_b)) => {
                    assert!(tile_a.data.iter().flatten().cloned().collect::<Vec<_>>().len() == self.config.n * self.config.n);
                    assert!(tile_b.data.iter().flatten().cloned().collect::<Vec<_>>().len() == self.config.n * self.config.n);
                    
                    assert!(token_a == token_b, "Tokens of input tiles do not match: {:?} != {:?}", token_a, token_b);

                    let default = match tile_a.data[0][0] {
                        Scalar::U32(_) => Scalar::U32(0),
                        Scalar::I32(_) => Scalar::I32(0),
                        Scalar::FP32(_) => Scalar::FP32(0.0),
                    };

                    let n = self.config.n;
                    let mut result = vec![vec![default; n]; n];

                    for i in 0..n {
                        for j in 0..n {
                            for k in 0..n {
                                match (result[i][j], tile_a.data[i][k], tile_b.data[k][j]) {
                                    (Scalar::U32(r), Scalar::U32(a), Scalar::U32(b)) => {
                                        result[i][j] = Scalar::U32(r + a * b);
                                    },
                                    (Scalar::I32(r), Scalar::I32(a), Scalar::I32(b)) => {
                                        result[i][j] = Scalar::I32(r + a * b);
                                    },
                                    (Scalar::FP32(r), Scalar::FP32(a), Scalar::FP32(b)) => {
                                        result[i][j] = Scalar::FP32(r + a * b);
                                    },
                                    _ => {
                                        panic!("Unsupported scalar types in multiplication: {:?}, {:?}, {:?}", result[i][j], tile_a.data[i][k], tile_b.data[k][j]);
                                    }
                                }
                            }
                        }
                    }

                    let result_tile = crate::hwsim::types::Tile { data: result };
                    self.output.enqueue(
                        &self.time,
                        dam::channel::ChannelElement {
                            time: self.time.tick() + self.config.n as u64,
                            data: ChannelMessage::Data(Data::Tile(result_tile), token_a),
                        },
                    ).unwrap();
                    self.input_a.dequeue(&self.time).unwrap();
                    self.input_b.dequeue(&self.time).unwrap();
                },
                (ChannelMessage::End, ChannelMessage::End) => {
                    // Both inputs are done, we can finish
                    self.output.enqueue(&self.time, dam::channel::ChannelElement { time: self.time.tick(), data: ChannelMessage::End }).unwrap();
                    self.input_a.dequeue(&self.time).unwrap();
                    self.input_b.dequeue(&self.time).unwrap();
                    break;
                },
                (a, b) => panic!("Unexpected data in MMU inputs: A: {:?}, B: {:?}", a, b),
            }
            self.time.incr_cycles(1);
        }
    }
}