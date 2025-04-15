use dam::types::DAMType;

use super::scalar::Scalar;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ScalarVec {
    pub data: Vec<Scalar>
}

impl ScalarVec {
    pub fn new(data: Vec<Scalar>) -> Self {
        Self { data }
    }
}

impl DAMType for ScalarVec {
    fn dam_size(&self) -> usize {
        std::mem::size_of_val(&self.data)
    }
}