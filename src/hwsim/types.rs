use dam::types::DAMType;

use super::scalar::Scalar;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ScalarVec {
    pub data: Vec<Scalar>
}

impl DAMType for ScalarVec {
    fn dam_size(&self) -> usize {
        std::mem::size_of_val(&self.data)
    }
}