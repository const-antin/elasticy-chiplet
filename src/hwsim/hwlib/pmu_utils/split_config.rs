// Configuration for splitting a dimension into chunks
#[derive(Debug, Clone)]
pub struct SplitConfig {
    pub rank: usize,       // dimension to split
    pub chunk_size: usize, // size of each chunk
}