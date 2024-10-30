use super::fill_cnt_pipeline::BuffId;

#[derive(Debug, Clone, Copy)]
pub enum ScalarRef {
    Buffer(BuffId),
}

#[macro_export]
macro_rules! scalar_ref {
    (Buffer;$id:expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::Ref($id)] }
    };
}

#[macro_export]
macro_rules! scalar_val {
    (i32;$val: expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::I32($val)] }
    };
    (f32;$val: expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::FP32($val)] }
    };
}
