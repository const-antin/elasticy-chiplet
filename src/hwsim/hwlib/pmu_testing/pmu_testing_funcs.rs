use dam::utility_contexts::GeneratorContext;

use crate::hwsim::{hwlib::pmu_utils::custom_checker::CustomCheckerContext, types::Data};

pub fn create_generator<I, F>(
    generator_fn: F,
    input_send: dam::channel::Sender<Data>,
) -> GeneratorContext<Data, I, F>
where
    I: Iterator<Item = Data> + Send + 'static,
    F: FnOnce() -> I + Send + Sync + 'static,
{
    GeneratorContext::new(generator_fn, input_send)
}

pub fn create_checker<I, F>(expected: F, checker_input: dam::channel::Receiver<Data>) -> CustomCheckerContext<I, F>
where
    I: Iterator<Item = Data> + Send + 'static,
    F: FnOnce() -> I + Send + Sync + 'static,
{
    CustomCheckerContext::new(expected, checker_input)
}