use dam::{channel::Receiver, context::Context, dam_macros::context_macro};
use crate::hwsim::{scalar::Scalar, types::ChannelMessage};

/// An exact validation context for checking a channel against an iterator.
#[context_macro]
pub struct CustomCheckerContext<IType, FType>
where
    IType: Iterator<Item = ChannelMessage>,
    FType: FnOnce() -> IType + Send + Sync,
{
    iterator: Option<FType>,
    input: Receiver<ChannelMessage>,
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
                            (ChannelMessage::Data(_, _), ChannelMessage::Data(_, _)) => {
                                // Both are Data messages, compare scalar values
                                if let (Ok(received_tile), Ok(expected_tile)) = (dequeued.data.to_tile(), expected.to_tile()) {
                                    // Flatten both tiles and compare scalar by scalar
                                    let received_scalars: Vec<&Scalar> = received_tile.data.iter().flatten().collect();
                                    let expected_scalars: Vec<&Scalar> = expected_tile.data.iter().flatten().collect();
                                    
                                    if received_scalars.len() != expected_scalars.len() {
                                        panic!("Scalar count mismatch: Expected {} scalars but found {}", expected_scalars.len(), received_scalars.len());
                                    }
                                    
                                    for (received_scalar, expected_scalar) in received_scalars.iter().zip(expected_scalars.iter()) {
                                        if received_scalar != expected_scalar {
                                            panic!("Mismatch on custom checker: Expected {:?} but found {:?}", expected_scalar, received_scalar);
                                        }
                                        // else {
                                        //     println!("Found correct value of {:?}", expected_scalar);
                                        // }
                                    }
                                }
                            },
                            (ChannelMessage::End, ChannelMessage::End) => {
                                // Both are End, this is correct
                                // println!("Found correct End message");
                            },
                            _ => {
                                // Message types don't match
                                panic!("Message type mismatch: Expected {:?} but found {:?}", expected, dequeued);
                            }
                        }
                    },
                    None => {
                        panic!("Ran out of expected values but received {:?}", dequeued);
                    }
                }
            }
            
            // Check if we still have expected values that weren't received
            if let Some(next_expected) = expected_iter.next() {
                panic!("Expected more values starting with {:?}, but input channel is empty", next_expected);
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
    pub fn new(iterator: FType, input: Receiver<ChannelMessage>) -> CustomCheckerContext<IType, FType> {
        let gc = CustomCheckerContext {
            iterator: Some(iterator),
            input,
            context_info: Default::default(),
        };
        gc.input.attach_receiver(&gc);
        gc
    }
}