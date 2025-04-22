use std::vec;

pub fn permuted_to_original_flat_index(
    output_idx: usize,
    orig_dims: &Vec<usize>,
    permutation: &Vec<usize>,
) -> usize {
    // Calculate original strides
    let mut orig_strides = vec![0; orig_dims.len()];
    let mut stride = 1;
    for i in (0..orig_dims.len()).rev() {
        orig_strides[i] = stride;
        stride *= orig_dims[i];
    }
    
    // Calculate permuted dimensions
    let mut perm_dims = vec![0; orig_dims.len()];
    for i in 0..permutation.len() {
        perm_dims[i] = orig_dims[permutation[i]];
    }
    
    // Calculate permuted strides
    let mut perm_strides = vec![0; perm_dims.len()];
    let mut stride = 1;
    for i in (0..perm_dims.len()).rev() {
        perm_strides[i] = stride;
        stride *= perm_dims[i];
    }
    
    // Map from output index to input index
    let mut input_idx = 0;
    let mut remaining = output_idx;
    
    for i in 0..perm_dims.len() {
        // Get the coordinate along dimension i in the permuted tensor
        let perm_coord = remaining / perm_strides[i];
        remaining %= perm_strides[i];
        
        // Map to the corresponding dimension in the original tensor
        let orig_dim = permutation[i];
        
        // Add the contribution to the original index
        input_idx += perm_coord * orig_strides[orig_dim];
    }
    
    input_idx
}

fn main() {
    let orig_dims = vec![2, 2, 3];
    let permutation = vec![2, 0, 1];

    for output_idx in 0..12 {
        let input_idx = permuted_to_original_flat_index(output_idx, &orig_dims, &permutation);
        println!("Output index: {}, Input index: {}", output_idx, input_idx);
    }
}