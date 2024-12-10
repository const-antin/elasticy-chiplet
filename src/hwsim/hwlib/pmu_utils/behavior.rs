/// Options for specifying the behavior of a datastore
#[derive(Debug, Clone, Copy)]
pub struct Behavior {
    /// Should the address wrap around on overflow
    pub mod_address: bool,

    /// Should the datastore use the default value for datatypes
    pub use_default_value: bool,
}

impl Default for Behavior {
    fn default() -> Self {
        Behavior {
            mod_address: false,
            use_default_value: false,
        }
    }
}
