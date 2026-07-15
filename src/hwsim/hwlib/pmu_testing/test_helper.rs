use crate::hwsim::scalar::Scalar;
use crate::hwsim::types::ScalarVec;
use dam::utility_contexts::{GeneratorContext, CustomCheckerContext};
use dam::simulation::ProgramBuilder;

pub fn make_generator<F>(pgb: &mut ProgramBuilder, data_fn: F) -> GeneratorContext
where
    F: Fn() -> impl Iterator<Item = ScalarVec> + Send + 'static,
{
    let (tx, rx) = pgb.unbounded();
    let gens = GeneratorContext::new(data_fn, tx);
    pgb.add_child(gens);
    gens
}

pub fn make_checker<F>(pgb: &mut ProgramBuilder, expected_fn: F) -> CustomCheckerContext
where
    F: Fn() -> impl Iterator<Item = ScalarVec> + Send + 'static,
{
    let (tx, rx) = pgb.unbounded();
    let check = CustomCheckerContext::new(expected_fn, rx);
    pgb.add_child(check);
    check
}
