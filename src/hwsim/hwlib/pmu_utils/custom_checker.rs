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
}

impl<IType, FType> Context for CustomCheckerContext<IType, FType>
where
    IType: Iterator<Item = ChannelMessage>,
    FType: FnOnce() -> IType + Send + Sync,
{
    fn init(&mut self) {}
    
    fn run(&mut self) {
        if let Some(iter_fn) = self.iterator.take() {
            let expected_scalars = iter_fn().flat_map(|scalar_vec| scalar_vec.to_tile()).collect::<Vec<_>>();
            let mut expected_iter = expected_scalars.iter();
            
            while let Ok(dequeued) = self.input.dequeue(&self.time) {
                for v in dequeued.data.to_tile() {
                    match expected_iter.next() {
                        Some(expected) => {
                            if v != expected {
                                panic!("Mismatch on custom checker: Expected {:?} but found {:?}", expected, v)
                            }
                            //  else {
                            //     println!("Found correct value of {:?}", expected);
                            // }
                        },
                        None => {
                            panic!("Ran out of expected values but received {:?}", v)
                        }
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