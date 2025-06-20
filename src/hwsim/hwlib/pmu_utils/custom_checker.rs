use dam::{channel::Receiver, context::Context, dam_macros::context_macro};
use crate::hwsim::types::ChannelMessage;

/// An exact validation context for checking a channel against an iterator.
#[context_macro]
pub struct CustomCheckerContext<IType, FType>
where
    IType: Iterator<Item = ChannelMessage>,
    FType: FnOnce() -> IType + Send + Sync,
{
    iterator: Option<FType>,
    input: Receiver<ChannelMessage>,
    index: usize,
}

impl<IType, FType> Context for CustomCheckerContext<IType, FType>
where
    IType: Iterator<Item = ChannelMessage>,
    FType: FnOnce() -> IType + Send + Sync,
{
    fn init(&mut self) {}
    
    fn run(&mut self) {
        if let Some(iter_fn) = self.iterator.take() {
            let expected_messages: Vec<ChannelMessage> = iter_fn().collect();
            let mut expected_iter = expected_messages.iter();
            
            while let Ok(dequeued) = self.input.dequeue(&self.time) {
                match expected_iter.next() {
                    Some(expected) => {
                        // First check if the message types match
                        match (&dequeued.data, expected) {
                            (ChannelMessage::Data(received_data, received_token), ChannelMessage::Data(expected_data, expected_token)) => {
                                // First check stop tokens match
                                if received_token != expected_token {
                                    panic!("Stop token mismatch at pmu {}: Expected token {} but found token {}", self.index, expected_token, received_token);
                                }
                                
                                // Then check tile content
                                if let (Ok(received_tile), Ok(expected_tile)) = (dequeued.data.to_tile(), expected.to_tile()) {
                                    if received_tile != expected_tile {
                                        panic!("Tile content mismatch at pmu {}: Expected {:?} \nbut found {:?}", self.index, expected_tile, received_tile);
                                    }
                                } else {
                                    // Handle non-tile data comparison
                                    if received_data != expected_data {
                                        panic!("Data content mismatch at pmu {}: Expected {:?} but found {:?}", self.index, expected_data, received_data);
                                    }
                                }
                            },
                            (ChannelMessage::End, ChannelMessage::End) => {
                                // Both are End, this is correct
                                // println!("Custom checker context found correct End message");
                            },
                            _ => {
                                // Message types don't match
                                panic!("Message type mismatch: Expected {:?} but found {:?}", expected, dequeued);
                            }
                        }
                    },
                    None => {
                        panic!("Ran out of expected values at pmu {} but received {:?}", self.index, dequeued);
                    }
                }
            }
            
            // Check if we still have expected values that weren't received
            if let Some(next_expected) = expected_iter.next() {
                panic!("Expected more values at pmu {} starting with {:?}, but input channel is empty", self.index, next_expected);
            }
        } else {
            panic!("Cannot run a CustomChecker twice!");
        }
    }
}

impl<IType, FType> CustomCheckerContext<IType, FType>
where
    IType: Iterator<Item = ChannelMessage>,
    FType: FnOnce() -> IType + Send + Sync,
{
    /// Constructs a new CustomChecker that validates the input channel against the provided iterator
    pub fn new(iterator: FType, input: Receiver<ChannelMessage>, index: usize) -> CustomCheckerContext<IType, FType> {
        let gc = CustomCheckerContext {
            iterator: Some(iterator),
            input,
            index,
            context_info: Default::default(),
        };
        gc.input.attach_receiver(&gc);
        gc
    }
}