use std::{fmt, str::FromStr};

use crate::hwsim::scalar::Scalar;

#[derive(Debug, Clone, Copy)]
pub enum StorageScalar {
    Int32(i32),
    Float32(f32),
}

impl Default for StorageScalar {
    fn default() -> Self {
        StorageScalar::Int32(0)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ParseScalarError;

impl fmt::Display for ParseScalarError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "invalid scalar value")
    }
}

impl FromStr for StorageScalar {
    type Err = ParseScalarError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.parse::<i32>() {
            Ok(val) => Ok(StorageScalar::Int32(val)),
            Err(_) => match s.parse::<f32>() {
                Ok(val) => Ok(StorageScalar::Float32(val)),
                Err(_) => Err(ParseScalarError),
            },
        }
    }
}

impl Into<Scalar> for StorageScalar {
    fn into(self) -> Scalar {
        match self {
            StorageScalar::Int32(val) => Scalar::I32(val),
            StorageScalar::Float32(val) => Scalar::FP32(val),
        }
    }
}

impl Into<StorageScalar> for Scalar {
    fn into(self) -> StorageScalar {
        match self {
            Scalar::Bit(_) => todo!(),
            Scalar::I32(val) => StorageScalar::Int32(val),
            Scalar::FP32(val) => StorageScalar::Float32(val),
            _ => todo!(),
        }
    }
}