use std::collections::HashMap;

use dam::types::StaticallySized;

#[derive(Debug, Copy, Clone, PartialEq, PartialOrd)]
pub enum Value {
    UInt(u32),
    Int(i32),
    Float(f32)
}

#[derive(Debug, Copy, Clone, PartialEq)]
pub enum ValueType {
    UInt,
    Int,
    Float,
    View, 
    ViewView
}

impl From<usize> for Value {
    fn from(v: usize) -> Self {
        Value::UInt(v as u32)
    }
}

impl TryInto<usize> for Value {
    type Error = &'static str;

    fn try_into(self) -> Result<usize, Self::Error> {
        match self {
            Value::UInt(v) => Ok(v as usize),
            Value::Int(v) => Ok(v as usize),
            _ => Err("Value not convertible")
        }
    }
}

impl StaticallySized for Value {
    const SIZE: usize = std::mem::size_of::<Value>();
}

impl Default for Value {
    fn default() -> Self {
        Value::UInt(0)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct StaticArray<const N: usize> {
    pub data: [Value; N]
}

impl<const N: usize> Default for StaticArray<N> {
    fn default() -> Self {
        Self {
            data: [Value::UInt(0); N],
        }
    }
}

impl<const N: usize> StaticallySized for StaticArray<N> {
    const SIZE: usize = N * std::mem::size_of::<Value>();
}

#[derive(Debug, Clone)]
pub struct Function<const N_INPUTS: usize, const N_OUTPUTS: usize> {
    pub operations: Vec<(Operation, usize)>,
}

impl<const N_INPUTS: usize, const N_OUTPUTS: usize> Function<N_INPUTS, N_OUTPUTS> {
    pub fn get_typeless_function(&self) -> TypelessFunction {
        TypelessFunction {
            operations: self.operations.clone(),
            n_inputs: N_INPUTS,
            n_outputs: N_OUTPUTS
        }
    }    
}

#[derive(Debug, Clone)]
pub struct TypelessFunction {
    pub operations: Vec<(Operation, usize)>,
    pub n_inputs: usize,
    pub n_outputs: usize
}

#[derive(Debug, Clone, PartialEq)]
pub struct RepeatStatic {
    pub op: Box<Operation>,
    pub expand_rank: usize, 
    pub expand_size: usize
}

#[derive(Clone, Debug, PartialEq)]
pub enum Operation {
    Add(Box<Operation>, Box<Operation>),
    Sub(Box<Operation>, Box<Operation>),
    Mul(Box<Operation>, Box<Operation>),
    Div(Box<Operation>, Box<Operation>),
    Max(Box<Operation>, Box<Operation>),
    Min(Box<Operation>, Box<Operation>),
    ScaleAdd(Box<Operation>, Box<Operation>, Box<Operation>), // a * x + b, a being the accumulator
    Exp(Box<Operation>),
    Square(Box<Operation>),
    Pow(Box<Operation>, Box<Operation>),
    Tanh(Box<Operation>),
    Concatenate(Box<Operation>),
    Identity(Box<Operation>),
    Constant(Value),
    Variable(usize, ValueType),
    RepeatStatic(RepeatStatic),
    ExpandStatic(Box<Operation>, HashMap<usize, usize>),
    Permute(Box<Operation>, Vec<usize>),
    CausalMask(Box<Operation>, Box<Operation>, Box<Operation>),
}

impl<const N_INPUTS: usize, const N_OUTPUTS: usize> Function<N_INPUTS, N_OUTPUTS> {
    pub fn eval(&self, x: &StaticArray<N_INPUTS>) -> StaticArray<N_OUTPUTS> {
        let mut output = [Value::UInt(0); N_OUTPUTS];
        for (op, t) in &self.operations {
            output[*t] = self.get_value(&x.data, op);
        }
        StaticArray { data: output }
    }

    pub fn sub(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l - r),
            (Value::Int(l), Value::Int(r)) => Value::Int(l - r),
            (Value::Float(l), Value::Float(r)) => Value::Float(l - r),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn exp(&self, x: &[Value; N_INPUTS], l: &Operation) -> Value {
        let l = self.get_value(x, l);
        match l {
            Value::UInt(l) => Value::UInt((l as f64).exp() as u32),
            Value::Int(l) => Value::Int((l as f64).exp() as i32),
            Value::Float(l) => Value::Float(l.exp()),
        }
    }

    pub fn add(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l + r),
            (Value::Int(l), Value::Int(r)) => Value::Int(l + r),
            (Value::Float(l), Value::Float(r)) => Value::Float(l + r),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn mul(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l * r),
            (Value::Int(l), Value::Int(r)) => Value::Int(l * r),
            (Value::Float(l), Value::Float(r)) => Value::Float(l * r),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn div(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l / r),
            (Value::Int(l), Value::Int(r)) => Value::Int(l / r),
            (Value::Float(l), Value::Float(r)) => Value::Float(l / r),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn max(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l.max(r)),
            (Value::Int(l), Value::Int(r)) => Value::Int(l.max(r)),
            (Value::Float(l), Value::Float(r)) => Value::Float(l.max(r)),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn min(&self, x: &[Value; N_INPUTS], l: &Operation, r: &Operation) -> Value {
        let l = self.get_value(x, l);
        let r = self.get_value(x, r);
        match (l, r) {
            (Value::UInt(l), Value::UInt(r)) => Value::UInt(l.min(r)),
            (Value::Int(l), Value::Int(r)) => Value::Int(l.min(r)),
            (Value::Float(l), Value::Float(r)) => Value::Float(l.min(r)),
            _ => panic!("Unsupported value types for addition"),
        }
    }

    pub fn identity(&self, x: &[Value; N_INPUTS], l: &Operation) -> Value {
        self.get_value(x, l)
    }

    pub fn get_value(&self, x: &[Value; N_INPUTS], f: &Operation) -> Value {
        match f {
            Operation::Add(l, r) => self.add(&x, &l, &r),
            Operation::Mul(l, r) => self.mul(&x, &l, &r),
            Operation::Sub(l, r) => self.sub(&x, &l, &r),
            Operation::Div(l, r) => self.div(&x, &l, &r),
            Operation::Max(l, r) => self.max(&x, &l, &r),
            Operation::Min(l, r) => self.min(&x, &l, &r),
            Operation::Exp(l) => self.exp(&x, &l),
            Operation::Identity(l) => self.identity(&x, &l),
            &Operation::Constant(v) => v.clone(),
            &Operation::Variable(i, _) => x[i].clone(),
            _ => panic!("Unsupported operation"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_function() {
        let f = Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0, ValueType::Int)), Box::new(Operation::Variable(1, ValueType::Int))), 1)
            ]
        };

        assert_eq!(f.eval(&StaticArray { data: [Value::Int(1), Value::Int(1)] }).data[0], Value::Int(3));
    }
}