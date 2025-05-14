use dam::utility_contexts::GeneratorContext;

use crate::hwsim::{hwlib::pmu_utils::custom_checker::CustomCheckerContext, types::ScalarVec};

pub fn create_generator<I, F>(
    generator_fn: F,
    input_send: dam::channel::Sender<ScalarVec>,
) -> GeneratorContext<ScalarVec, I, F>
where
    I: Iterator<Item = ScalarVec> + Send + 'static,
    F: FnOnce() -> I + Send + Sync + 'static,
{
    GeneratorContext::new(generator_fn, input_send)
}

pub fn create_checker<I, F>(expected: F, checker_input: dam::channel::Receiver<ScalarVec>) -> CustomCheckerContext<I, F>
where
    I: Iterator<Item = ScalarVec> + Send + 'static,
    F: FnOnce() -> I + Send + Sync + 'static,
{
    CustomCheckerContext::new(expected, checker_input)
}