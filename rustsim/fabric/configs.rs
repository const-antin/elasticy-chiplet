//! Port of `src/SCU/Configs.bsv` — operator/element configuration unions.
//!
//! Ported incrementally: the variants needed by already-ported operators are
//! present; more are added as further subsystems are ported.

use super::params::{MAX_FANIN, REASSEMBLE_MAX_NUM_INPUTS};
use super::types::{
    add_tile, div_tile, mul_tile, negate_tile, physical_tile, ComputeType, GlobalPortID, Location,
    OrderIndex, Scalar, StopToken, StreamID, Tile,
};

/// Real multi-fragment wire encoding (`splitReconfigToFragments`'s inverse):
/// every dispatchable config round-trips through a flat `Vec<u16>` of
/// `Tag_Reconfig_Fragment` payloads. [`FragWriter`]/[`FragReader`] are the
/// primitive read/write cursors; [`FragmentCodec`] is implemented per type —
/// by hand for primitives and domain types below, via the [`frag_struct`]/
/// [`frag_enum_variants`] macros for everything else — so a group's
/// `Ingress` can decode a [`ReconfigurableAnyConfig`] directly out of a
/// reassembled fragment burst, with no side-channel lookup table.
pub struct FragWriter {
    buf: Vec<u16>,
}
impl FragWriter {
    pub fn new() -> Self {
        FragWriter { buf: Vec::new() }
    }
    pub fn write_u16(&mut self, v: u16) {
        self.buf.push(v);
    }
    pub fn into_vec(self) -> Vec<u16> {
        self.buf
    }
}
impl Default for FragWriter {
    fn default() -> Self {
        Self::new()
    }
}

pub struct FragReader<'a> {
    buf: &'a [u16],
    pos: usize,
}
impl<'a> FragReader<'a> {
    pub fn new(buf: &'a [u16]) -> Self {
        FragReader { buf, pos: 0 }
    }
    pub fn read_u16(&mut self) -> u16 {
        let v = self.buf.get(self.pos).copied().unwrap_or(0);
        self.pos += 1;
        v
    }
}

pub trait FragmentCodec: Sized {
    fn encode(&self, w: &mut FragWriter);
    fn decode(r: &mut FragReader) -> Self;
}

impl FragmentCodec for u16 {
    fn encode(&self, w: &mut FragWriter) {
        w.write_u16(*self);
    }
    fn decode(r: &mut FragReader) -> Self {
        r.read_u16()
    }
}
impl FragmentCodec for u8 {
    fn encode(&self, w: &mut FragWriter) {
        w.write_u16(*self as u16);
    }
    fn decode(r: &mut FragReader) -> Self {
        r.read_u16() as u8
    }
}
impl FragmentCodec for bool {
    fn encode(&self, w: &mut FragWriter) {
        w.write_u16(*self as u16);
    }
    fn decode(r: &mut FragReader) -> Self {
        r.read_u16() != 0
    }
}
impl FragmentCodec for u32 {
    fn encode(&self, w: &mut FragWriter) {
        w.write_u16((*self & 0xFFFF) as u16);
        w.write_u16((*self >> 16) as u16);
    }
    fn decode(r: &mut FragReader) -> Self {
        let lo = r.read_u16() as u32;
        let hi = r.read_u16() as u32;
        lo | (hi << 16)
    }
}
impl FragmentCodec for i64 {
    fn encode(&self, w: &mut FragWriter) {
        let bits = *self as u64;
        for shift in [0, 16, 32, 48] {
            w.write_u16(((bits >> shift) & 0xFFFF) as u16);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        let mut bits: u64 = 0;
        for shift in [0, 16, 32, 48] {
            bits |= (r.read_u16() as u64) << shift;
        }
        bits as i64
    }
}
impl FragmentCodec for u128 {
    fn encode(&self, w: &mut FragWriter) {
        for shift in (0..128).step_by(16) {
            w.write_u16(((*self >> shift) & 0xFFFF) as u16);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        let mut bits: u128 = 0;
        for shift in (0..128).step_by(16) {
            bits |= (r.read_u16() as u128) << shift;
        }
        bits
    }
}
impl FragmentCodec for usize {
    fn encode(&self, w: &mut FragWriter) {
        (*self as u32).encode(w);
    }
    fn decode(r: &mut FragReader) -> Self {
        u32::decode(r) as usize
    }
}
impl<T: FragmentCodec> FragmentCodec for Option<T> {
    fn encode(&self, w: &mut FragWriter) {
        w.write_u16(self.is_some() as u16);
        if let Some(v) = self {
            v.encode(w);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        if r.read_u16() != 0 {
            Some(T::decode(r))
        } else {
            None
        }
    }
}
impl<T: FragmentCodec, const N: usize> FragmentCodec for [T; N] {
    fn encode(&self, w: &mut FragWriter) {
        for v in self.iter() {
            v.encode(w);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        std::array::from_fn(|_| T::decode(r))
    }
}
impl FragmentCodec for Vec<u32> {
    fn encode(&self, w: &mut FragWriter) {
        (self.len() as u16).encode(w);
        for v in self {
            v.encode(w);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        let n = u16::decode(r) as usize;
        (0..n).map(|_| u32::decode(r)).collect()
    }
}
impl FragmentCodec for Vec<i64> {
    fn encode(&self, w: &mut FragWriter) {
        (self.len() as u16).encode(w);
        for v in self {
            v.encode(w);
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        let n = u16::decode(r) as usize;
        (0..n).map(|_| i64::decode(r)).collect()
    }
}

impl FragmentCodec for Location {
    fn encode(&self, w: &mut FragWriter) {
        self.x.encode(w);
        self.y.encode(w);
    }
    fn decode(r: &mut FragReader) -> Self {
        Location {
            x: u32::decode(r),
            y: u32::decode(r),
        }
    }
}
impl FragmentCodec for ComputeType {
    fn encode(&self, w: &mut FragWriter) {
        let tag: u16 = match self {
            ComputeType::IO => 0,
            ComputeType::PMU => 1,
            ComputeType::MMU => 2,
            ComputeType::CU => 3,
            ComputeType::MU => 4,
            ComputeType::Stats => 5,
        };
        w.write_u16(tag);
    }
    fn decode(r: &mut FragReader) -> Self {
        match r.read_u16() {
            0 => ComputeType::IO,
            1 => ComputeType::PMU,
            2 => ComputeType::MMU,
            3 => ComputeType::CU,
            4 => ComputeType::MU,
            5 => ComputeType::Stats,
            other => panic!("unknown ComputeType tag {other}"),
        }
    }
}
impl FragmentCodec for StreamID {
    fn encode(&self, w: &mut FragWriter) {
        self.id.encode(w);
        self.compute_type.encode(w);
    }
    fn decode(r: &mut FragReader) -> Self {
        StreamID {
            id: u32::decode(r),
            compute_type: ComputeType::decode(r),
        }
    }
}
impl FragmentCodec for GlobalPortID {
    fn encode(&self, w: &mut FragWriter) {
        self.sid.encode(w);
        self.pid.encode(w);
    }
    fn decode(r: &mut FragReader) -> Self {
        GlobalPortID {
            sid: StreamID::decode(r),
            pid: u32::decode(r),
        }
    }
}

/// Encode/decode a plain struct's `FragmentCodec` by encoding every named
/// field in order (no tag — the caller already knows the type).
#[macro_export]
macro_rules! frag_struct {
    ($ty:ident { $($field:ident),+ $(,)? }) => {
        impl FragmentCodec for $ty {
            fn encode(&self, w: &mut FragWriter) {
                $( self.$field.encode(w); )+
            }
            fn decode(r: &mut FragReader) -> Self {
                $ty { $( $field: FragmentCodec::decode(r), )+ }
            }
        }
    };
}

/// Encode/decode a tagged enum's `FragmentCodec`: a `u16` tag followed by
/// the active variant's single inner value.
#[macro_export]
macro_rules! frag_enum_variants {
    ($ty:ident { $($variant:ident($inner:ty) = $tag:literal),+ $(,)? }) => {
        impl FragmentCodec for $ty {
            fn encode(&self, w: &mut FragWriter) {
                match self {
                    $( $ty::$variant(v) => { w.write_u16($tag); v.encode(w); } )+
                }
            }
            fn decode(r: &mut FragReader) -> Self {
                match r.read_u16() {
                    $( $tag => $ty::$variant(<$inner as FragmentCodec>::decode(r)), )+
                    other => panic!(concat!("unknown ", stringify!($ty), " tag {}"), other),
                }
            }
        }
    };
}

/// Encode/decode a fieldless enum's `FragmentCodec` as a plain `u16` tag.
macro_rules! frag_fieldless_enum {
    ($ty:ident { $($variant:ident = $tag:literal),+ $(,)? }) => {
        impl FragmentCodec for $ty {
            fn encode(&self, w: &mut FragWriter) {
                let tag: u16 = match self { $( $ty::$variant => $tag, )+ };
                w.write_u16(tag);
            }
            fn decode(r: &mut FragReader) -> Self {
                match r.read_u16() {
                    $( $tag => $ty::$variant, )+
                    other => panic!(concat!("unknown ", stringify!($ty), " tag {}"), other),
                }
            }
        }
    };
}

/// Mirrors BSV's `HasStreamID`/`HasPlacement`/`HasOrderIndex` typeclasses
/// (`src/Scheduler/Scheduler.bsv`): every config the scheduler can dispatch
/// must expose its stream identity, compiler-assigned grid placement, and
/// ordering-constraint tag.
pub trait SchedulableConfig {
    fn stream_id(&self) -> StreamID;
    fn placement(&self) -> Option<Location>;
    fn order_index(&self) -> OrderIndex;
    /// Serialize into `Tag_Reconfig_Fragment` payload chunks
    /// (`splitReconfigToFragments` in BSV) for the scheduler's multi-fragment
    /// dispatch: a [`frag_tags`] tag identifying which [`ReconfigurableAnyConfig`]
    /// variant this is, followed by the concrete config's [`FragmentCodec`]
    /// encoding — real per-field bit-packing, not a side-channel lookup key.
    /// A group's `Ingress` decodes the reassembled burst straight back into a
    /// [`ReconfigurableAnyConfig`] via [`FragmentCodec::decode`], no registry
    /// needed.
    fn to_fragments(&self) -> Vec<u16>;
}

/// Tags identifying each [`ReconfigurableAnyConfig`] variant on the wire —
/// shared between [`ReconfigurableAnyConfig`]'s own `FragmentCodec` and every
/// concrete group config's `to_fragments`, so the two can never drift apart.
pub mod frag_tags {
    pub const COMPUTE_DIRECT: u16 = 0;
    pub const META_CHAIN_3: u16 = 1;
    pub const MATMUL_0PRE_0POST: u16 = 2;
    pub const PMU_3META_COMPUTE: u16 = 3;
    pub const IO_3META: u16 = 4;
    pub const IO_3META_PMU: u16 = 6;
    pub const EGRESS_FORWARDER: u16 = 5;
}

/// `Reconfigurable_Any_Config` (`src/SCU/Groups/Reconfigurable_Any.bsv`) — the
/// unified config union the scheduler fragments and dispatches over the
/// interconnect.
#[derive(Clone, Debug, serde::Serialize)]
pub enum ReconfigurableAnyConfig {
    ComputeDirect(super::groups::ComputeDirectConfig),
    MetaChain3(super::groups::MetaChain3Config),
    Matmul0Pre0Post(super::groups::Matmul0Pre0PostConfig),
    Pmu3MetaCompute(super::groups::Pmu3MetaComputeConfig),
    Io3Meta(super::groups::Io3MetaConfig),
    Io3MetaPmu(super::groups::Io3MetaPmuConfig),
    EgressForwarder(super::groups::EgressForwarderConfig),
}

impl FragmentCodec for ReconfigurableAnyConfig {
    fn encode(&self, w: &mut FragWriter) {
        match self {
            ReconfigurableAnyConfig::ComputeDirect(c) => {
                w.write_u16(frag_tags::COMPUTE_DIRECT);
                c.encode(w);
            }
            ReconfigurableAnyConfig::MetaChain3(c) => {
                w.write_u16(frag_tags::META_CHAIN_3);
                c.encode(w);
            }
            ReconfigurableAnyConfig::Matmul0Pre0Post(c) => {
                w.write_u16(frag_tags::MATMUL_0PRE_0POST);
                c.encode(w);
            }
            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => {
                w.write_u16(frag_tags::PMU_3META_COMPUTE);
                c.encode(w);
            }
            ReconfigurableAnyConfig::Io3Meta(c) => {
                w.write_u16(frag_tags::IO_3META);
                c.encode(w);
            }
            ReconfigurableAnyConfig::Io3MetaPmu(c) => {
                w.write_u16(frag_tags::IO_3META_PMU);
                c.encode(w);
            }
            ReconfigurableAnyConfig::EgressForwarder(c) => {
                w.write_u16(frag_tags::EGRESS_FORWARDER);
                c.encode(w);
            }
        }
    }
    fn decode(r: &mut FragReader) -> Self {
        match r.read_u16() {
            frag_tags::COMPUTE_DIRECT => {
                ReconfigurableAnyConfig::ComputeDirect(FragmentCodec::decode(r))
            }
            frag_tags::META_CHAIN_3 => {
                ReconfigurableAnyConfig::MetaChain3(FragmentCodec::decode(r))
            }
            frag_tags::MATMUL_0PRE_0POST => {
                ReconfigurableAnyConfig::Matmul0Pre0Post(FragmentCodec::decode(r))
            }
            frag_tags::PMU_3META_COMPUTE => {
                ReconfigurableAnyConfig::Pmu3MetaCompute(FragmentCodec::decode(r))
            }
            frag_tags::IO_3META => ReconfigurableAnyConfig::Io3Meta(FragmentCodec::decode(r)),
            frag_tags::IO_3META_PMU => ReconfigurableAnyConfig::Io3MetaPmu(FragmentCodec::decode(r)),
            frag_tags::EGRESS_FORWARDER => {
                ReconfigurableAnyConfig::EgressForwarder(FragmentCodec::decode(r))
            }
            other => panic!("unknown ReconfigurableAnyConfig tag {other}"),
        }
    }
}

impl SchedulableConfig for ReconfigurableAnyConfig {
    fn stream_id(&self) -> StreamID {
        match self {
            ReconfigurableAnyConfig::ComputeDirect(c) => c.stream_id(),
            ReconfigurableAnyConfig::MetaChain3(c) => c.stream_id(),
            ReconfigurableAnyConfig::Matmul0Pre0Post(c) => c.stream_id(),
            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.stream_id(),
            ReconfigurableAnyConfig::Io3Meta(c) => c.stream_id(),
            ReconfigurableAnyConfig::Io3MetaPmu(c) => c.stream_id(),
            ReconfigurableAnyConfig::EgressForwarder(c) => c.stream_id(),
        }
    }
    fn placement(&self) -> Option<Location> {
        match self {
            ReconfigurableAnyConfig::ComputeDirect(c) => c.placement(),
            ReconfigurableAnyConfig::MetaChain3(c) => c.placement(),
            ReconfigurableAnyConfig::Matmul0Pre0Post(c) => c.placement(),
            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.placement(),
            ReconfigurableAnyConfig::Io3Meta(c) => c.placement(),
            ReconfigurableAnyConfig::Io3MetaPmu(c) => c.placement(),
            ReconfigurableAnyConfig::EgressForwarder(c) => c.placement(),
        }
    }
    fn order_index(&self) -> OrderIndex {
        match self {
            ReconfigurableAnyConfig::ComputeDirect(c) => c.order_index(),
            ReconfigurableAnyConfig::MetaChain3(c) => c.order_index(),
            ReconfigurableAnyConfig::Matmul0Pre0Post(c) => c.order_index(),
            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.order_index(),
            ReconfigurableAnyConfig::Io3Meta(c) => c.order_index(),
            ReconfigurableAnyConfig::Io3MetaPmu(c) => c.order_index(),
            ReconfigurableAnyConfig::EgressForwarder(c) => c.order_index(),
        }
    }
    fn to_fragments(&self) -> Vec<u16> {
        match self {
            ReconfigurableAnyConfig::ComputeDirect(c) => c.to_fragments(),
            ReconfigurableAnyConfig::MetaChain3(c) => c.to_fragments(),
            ReconfigurableAnyConfig::Matmul0Pre0Post(c) => c.to_fragments(),
            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.to_fragments(),
            ReconfigurableAnyConfig::Io3Meta(c) => c.to_fragments(),
            ReconfigurableAnyConfig::Io3MetaPmu(c) => c.to_fragments(),
            ReconfigurableAnyConfig::EgressForwarder(c) => c.to_fragments(),
        }
    }
}

/// `ConfiguredState` (from `src/Types.bsv`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ConfiguredState {
    NotSelected,
    SelectedButNotConfigured,
    Configured,
}

/// `Opcode`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub enum Opcode {
    AddBf16,
    SubBf16,
    MulBf16,
    DivBf16,
    LtBf16,
    MaxBf16,
    MinBf16,
    ExpBf16,
    PowBf16,
    CosBf16,
    SinBf16,
    LeqBf16,
    ModuloBf16,
    NegateBf16,
    Id,
    SquareBf16,
    TanhBf16,
    MatmulBf16,
    MatmulTBf16,
    ScaleAddBf16,
    SiluBf16,
}
frag_fieldless_enum!(Opcode {
    AddBf16 = 0, SubBf16 = 1, MulBf16 = 2, DivBf16 = 3, LtBf16 = 4, MaxBf16 = 5, MinBf16 = 6,
    ExpBf16 = 7, PowBf16 = 8, CosBf16 = 9, SinBf16 = 10, LeqBf16 = 11, ModuloBf16 = 12,
    NegateBf16 = 13, Id = 14, SquareBf16 = 15, TanhBf16 = 16, MatmulBf16 = 17, MatmulTBf16 = 18,
    ScaleAddBf16 = 19, SiluBf16 = 20,
});

/// Element-wise binary ALU (`compute_binary`). Covers the integer-mode opcodes
/// used by the current `TILE_SIZE = 1` configuration; unsupported transcendental
/// ops fall back to `add` (matching the `addBF16` stub used by `mkAccum`).
pub fn compute_binary(x: &Tile, y: &Tile, opc: Opcode) -> Tile {
    match opc {
        Opcode::AddBf16 | Opcode::ScaleAddBf16 => add_tile(x, y),
        Opcode::SubBf16 => physical_tile(x, y),
        Opcode::MulBf16 => mul_tile(x, y),
        Opcode::DivBf16 => div_tile(x, y),
        Opcode::MaxBf16 => map2(x, y, |a, b| a.max(b)),
        Opcode::MinBf16 => map2(x, y, |a, b| a.min(b)),
        Opcode::LtBf16 => map2(x, y, |a, b| (a < b) as i64),
        Opcode::LeqBf16 => map2(x, y, |a, b| (a <= b) as i64),
        Opcode::ModuloBf16 => map2(x, y, |a, b| if b == 0 { 0 } else { a.wrapping_rem(b) }),
        Opcode::MatmulBf16 | Opcode::MatmulTBf16 => super::types::matmul_t_tile(x, y),
        _ => add_tile(x, y),
    }
}

/// Element-wise unary ALU (`compute_unary`).
pub fn compute_unary(x: &Tile, opc: Opcode) -> Tile {
    match opc {
        Opcode::ExpBf16 => {
            // The low 16 bits of each simulator lane hold an encoded BF16.
            let mut out = Tile::zero();
            for (dst, &src) in out.vals.iter_mut().zip(&x.vals) {
                let v = f32::from_bits((src as u32) << 16);
                let y = v.exp();
                // Round to nearest, ties to even. Canonicalize NaNs as in BF16Exp.
                let bits = y.to_bits();
                *dst = if y.is_nan() {
                    0x7fc0
                } else {
                    ((bits + 0x7fff + ((bits >> 16) & 1)) >> 16) as i64
                };
            }
            out
        }
        Opcode::NegateBf16 => negate_tile(x),
        Opcode::SquareBf16 => mul_tile(x, x),
        Opcode::Id => x.clone(),
        _ => x.clone(),
    }
}

fn map2(a: &Tile, b: &Tile, f: impl Fn(i64, i64) -> i64) -> Tile {
    use super::params::{scalar_mask, TILE_SIZE_SQUARE};
    let mut out = Tile::zero();
    for i in 0..TILE_SIZE_SQUARE {
        out.vals[i] = scalar_mask(f(a.vals[i], b.vals[i]));
    }
    out
}

/// `AccumulateConfig` (`Tag_Accum`).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AccumulateConfig {
    pub opc: Opcode,
    pub rank: StopToken,
    pub init: Scalar,
    pub input_idx: usize,
    pub output_idx: usize,
}
frag_struct!(AccumulateConfig {
    opc,
    rank,
    init,
    input_idx,
    output_idx
});

/// `AccumulateLogicalTileConfig` (`Tag_AccumLogicalTile`).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AccumulateLogicalTileConfig {
    pub opc: Opcode,
    pub rank: StopToken,
    pub input_idx: usize,
    pub partial_input_idx: usize,
    pub partial_output_idx: usize,
    pub output_idx: usize,
}
frag_struct!(AccumulateLogicalTileConfig {
    opc,
    rank,
    input_idx,
    partial_input_idx,
    partial_output_idx,
    output_idx
});

/// `UnaryMapConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct UnaryMapConfig {
    pub opc: Opcode,
    pub input_idx: usize,
    pub output_idx: usize,
}
frag_struct!(UnaryMapConfig {
    opc,
    input_idx,
    output_idx
});

/// `BinaryMapConfig`. `tokens_from_input_1` mirrors the BSV field of the
/// same name (see `BinaryMap.bsv`): when set, physical st/end_token come
/// from input 1 and logical t_st is the maximum of both operands, preserving
/// Select's final loop marker. Otherwise all tokens come from input 0.
/// This mode is used for folds where input 0 is
/// loop-carried state with no meaningful tokens of its own (e.g. a Scan
/// loop's Select feedback). Codegen derives it from the IR Map's
/// `st_from_input == Some(1)`; rustsim used to silently drop it and always
/// take input 0's tokens, which erased the per-invocation stream boundaries
/// a multi-invocation Scan's fold output must carry for `TakeLast`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct BinaryMapConfig {
    pub opc: Opcode,
    pub input_idx: [usize; 2],
    pub output_idx: usize,
    pub tokens_from_input_1: bool,
    /// Mirror of the BSV field: skip the strict `st1 == st2` agreement check
    /// while still taking the output's tokens from input 0. Codegen sets it
    /// whenever the IR Map made an explicit `st_from_input` choice. The Rust
    /// simulators never had the check, so this only matters for BSV parity.
    pub skip_stop_token_check: bool,
}
frag_struct!(BinaryMapConfig {
    opc,
    input_idx,
    output_idx,
    tokens_from_input_1,
    skip_stop_token_check
});

/// `ReconfigurableComputeUnitConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ReconfigurableComputeUnitConfig {
    AccumRetile(AccumRetileConfig),
    TiledRetileStreamify(TiledRetileStreamifyConfig),
    AccumLogicalTile(AccumulateLogicalTileConfig),
    Accum(AccumulateConfig),
    UnaryMap(UnaryMapConfig),
    BinaryMap(BinaryMapConfig),
}
frag_enum_variants!(ReconfigurableComputeUnitConfig {
    AccumRetile(AccumRetileConfig) = 0,
    TiledRetileStreamify(TiledRetileStreamifyConfig) = 3,
    AccumLogicalTile(AccumulateLogicalTileConfig) = 4,
    Accum(AccumulateConfig) = 5,
    UnaryMap(UnaryMapConfig) = 6,
    BinaryMap(BinaryMapConfig) = 7,
});

/// `BroadcastConfig`. `output_idx[i] = Some(phys)` enables output lane `i`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct BroadcastConfig {
    pub input_idx: usize,
    pub output_idx: [Option<usize>; super::params::NUM_PORTS],
}
frag_struct!(BroadcastConfig {
    input_idx,
    output_idx
});

/// `PromoteConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct PromoteConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub rank: StopToken,
}
frag_struct!(PromoteConfig {
    input_idx,
    output_idx,
    rank
});

/// `FlattenConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct FlattenConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub rank: StopToken,
}
frag_struct!(FlattenConfig {
    input_idx,
    output_idx,
    rank
});

/// `RepeatStaticConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct RepeatStaticConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub num_repeats: u16,
}
frag_struct!(RepeatStaticConfig {
    input_idx,
    output_idx,
    num_repeats
});

/// `PrinterConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct PrinterConfig {
    pub input_idx: usize,
}
frag_struct!(PrinterConfig { input_idx });

/// `CounterConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct CounterConfig {
    pub input_idx: Option<usize>,
    pub output_idx: usize,
    pub max: u16,
}
frag_struct!(CounterConfig {
    input_idx,
    output_idx,
    max
});

/// `SelectConfig` — `Scan`-loop feedback register (mirrors real hardware's
/// `Select.bsv` / DAM's `select.rs`). `trigger_input_idx` is the SAME
/// trigger-shaped port convention `CounterConfig::input_idx` uses: step 0 of
/// every invocation jointly reads `trigger_input_idx` (only its inline end
/// flag matters, captured for later -- its payload is ignored) and
/// `ctr_max_input_idx` (a real per-invocation trip-count tile, not a
/// compile-time constant), never `feedback_input_idx`. `init_value`/
/// `init_st`/`init_t_st` are config-baked (from `SelectInit`, not an input
/// edge) and are broadcast across the tile (`scalar_to_tile` in
/// `Select.bsv`) as step 0's output. Steps `1..ctr_max-1` forward
/// `feedback_input_idx` verbatim (data/st/t_st), with the output's own end
/// flag overridden by the captured trigger end flag applied only at the
/// real last step (`ctr_max-1`). Every invocation -- including the final
/// one -- also discards exactly one extra `feedback_input_idx` tile before
/// it's done (see `select.rs`'s `discard_one_feedback` doc): a real
/// upstream fold always produces one fold per `Select` output step, but
/// `Select` itself only ever reads back `ctr_max - 1` of them.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct SelectConfig {
    pub trigger_input_idx: usize,
    pub ctr_max_input_idx: usize,
    pub feedback_input_idx: usize,
    pub output_idx: usize,
    pub init_value: u16,
    pub init_st: u8,
    pub init_t_st: u8,
    /// Independent control contexts, one per physical tile of the
    /// `Scan`'s carried state (`1` = original single-loop behaviour).
    /// Bounded by `params::MAX_SCAN_CONTEXTS`; set by the downtiler's
    /// `visit_scan`. See `docs/scan-multi-physical-tile-state-design.md` §6.
    pub num_contexts: u16,
    /// OPTIONAL per-step index port (GH#3 ragged-padding mask). `None`
    /// routes no second output. Encoded as BSV `Maybe#(UInt#(TLog#(NUM_PORTS)))`,
    /// same shape as `CounterConfig.input_idx`.
    ///
    /// NOTE: adding this field widens the packed config. `Configs.bsv` and
    /// this struct MUST land together -- a width mismatch between the two
    /// presents as a deadlock, not as an error, and `make b_sim` will happily
    /// run a stale binary. Use `make lightning`.
    pub index_output_idx: Option<usize>,
    /// When `true`, `index_output_idx` emits each context's final feedback
    /// tile (in AwaitingDiscard) instead of per-step indices (`t_st`-free
    /// Reduce mode).
    pub emit_final: bool,
    /// When `> 0`, enables stop-token-triggered zero-padding ragged Reduce
    /// mode (no `ctr_max` count stream, no `trigger` lane).
    pub stop_rank: u8,
}
frag_struct!(SelectConfig {
    trigger_input_idx,
    ctr_max_input_idx,
    feedback_input_idx,
    output_idx,
    init_value,
    init_st,
    init_t_st,
    num_contexts,
    index_output_idx,
    emit_final,
    stop_rank
});

/// `TakeLastConfig` — keeps the tiles of the last LOGICAL tile on the
/// stream (mirrors `TakeLast.bsv` / DAM's `take_last.rs`). `rank` is the
/// logical level the scanned axis closes at, compared against `t_st` and
/// never against `st`: a downtiled logical tile arrives as several
/// physical tiles which all have to survive, and `t_st` (unlike `st`)
/// is constant across them. No ctr/tc parameters needed.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct TakeLastConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub rank: u8,
}
frag_struct!(TakeLastConfig {
    input_idx,
    output_idx,
    rank
});

/// `RotateConfig` — round-robin demux with two outputs.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct RotateConfig {
    pub input_idx: usize,
    pub output_idx: [usize; 2],
}
frag_struct!(RotateConfig {
    input_idx,
    output_idx
});

/// `ParallelHelperConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ParallelHelperConfig {
    pub input_idx: usize,
    pub output_idx: [usize; 2],
}
frag_struct!(ParallelHelperConfig {
    input_idx,
    output_idx
});

/// `DeparallelizeConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct DeparallelizeConfig {
    pub input_idx: [usize; 2],
    pub output_idx: usize,
}
frag_struct!(DeparallelizeConfig {
    input_idx,
    output_idx
});

/// `ExpandRefConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ExpandRefConfig {
    pub input_data: usize,
    pub input_ref: usize,
    pub output_idx: usize,
    pub rank: StopToken,
}
frag_struct!(ExpandRefConfig {
    input_data,
    input_ref,
    output_idx,
    rank
});

/// `RepeatRefConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct RepeatRefConfig {
    pub input_data: usize,
    pub input_ref: usize,
    pub output_idx: usize,
    pub rank: StopToken,
}
frag_struct!(RepeatRefConfig {
    input_data,
    input_ref,
    output_idx,
    rank
});

/// `PromoteOuterConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct PromoteOuterConfig {
    pub input_idx: [usize; 2],
    pub output_idx: usize,
}
frag_struct!(PromoteOuterConfig {
    input_idx,
    output_idx
});

/// `ReassembleConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ReassembleConfig {
    pub input_idx: [Option<usize>; REASSEMBLE_MAX_NUM_INPUTS],
    pub sel_fifo_idx: usize,
    pub output_idx: usize,
    pub num_inputs: u8,
    pub idx_lo: u8,
    pub idx_hi: u8,
    pub partition_indices: [u8; MAX_FANIN],
}
frag_struct!(ReassembleConfig {
    input_idx,
    sel_fifo_idx,
    output_idx,
    num_inputs,
    idx_lo,
    idx_hi,
    partition_indices,
});

/// `ParallelSyncConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ParallelSyncConfig {
    pub input_idx: [usize; 2],
    pub output_idx: [usize; 2],
}
frag_struct!(ParallelSyncConfig {
    input_idx,
    output_idx
});

/// `TiledRetileStreamifyConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct TiledRetileStreamifyConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub filter_mask: bool,
    pub split_row: bool,
}
frag_struct!(TiledRetileStreamifyConfig {
    input_idx,
    output_idx,
    filter_mask,
    split_row
});

/// `AccumRetileConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AccumRetileConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub rank: StopToken,
}
frag_struct!(AccumRetileConfig {
    input_idx,
    output_idx,
    rank
});

/// `ThresholdConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ThresholdConfig {
    pub input_idx: usize,
    pub data_output_idx: usize,
    pub pred_output_idx: usize,
    pub rank: StopToken,
    pub threshold: u32,
}
frag_struct!(ThresholdConfig {
    input_idx,
    data_output_idx,
    pred_output_idx,
    rank,
    threshold
});

/// `ReshapeConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ReshapeConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub split_dim: u8,
    pub chunk_size: u16,
    pub pad_value: Option<Scalar>,
}
frag_struct!(ReshapeConfig {
    input_idx,
    output_idx,
    split_dim,
    chunk_size,
    pad_value
});

/// `TiledReshapeConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct TiledReshapeConfig {
    pub input_idx: usize,
    pub output_idx: usize,
    pub chunk_size: u8,
    pub num_cols: u8,
    pub num_rows: u8,
    pub pad_value: Option<Scalar>,
}
frag_struct!(TiledReshapeConfig {
    input_idx,
    output_idx,
    chunk_size,
    num_cols,
    num_rows,
    pad_value
});

/// `PartitionConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct PartitionConfig {
    pub input_idx: usize,
    pub sel_idx: usize,
    pub output_idx: [Option<usize>; super::params::NUM_PORTS],
    pub min_sel_idx: u8,
    pub hold_rank: StopToken,
}
frag_struct!(PartitionConfig {
    input_idx,
    sel_idx,
    output_idx,
    min_sel_idx,
    hold_rank
});

/// `ParallelizeConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ParallelizeConfig {
    pub input_idx: usize,
    pub output_idx: [Option<usize>; super::params::NUM_PORTS],
    pub par_factor: u8,
    pub grid_rows: u16,
    pub grid_cols: u16,
}
frag_struct!(ParallelizeConfig {
    input_idx,
    output_idx,
    par_factor,
    grid_rows,
    grid_cols
});

/// `EagerMergeConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct EagerMergeConfig {
    pub data_inputs: [usize; 2],
    pub selector_inputs: [Option<usize>; 2],
    pub output_idx: usize,
    pub selector_output_idx: usize,
    pub merge_rank: StopToken,
    pub input_offsets: [u8; 2],
}
frag_struct!(EagerMergeConfig {
    data_inputs,
    selector_inputs,
    output_idx,
    selector_output_idx,
    merge_rank,
    input_offsets,
});

/// `ReconfigurableMetaUnitConfig` — ported variants so far.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ReconfigurableMetaUnitConfig {
    Broadcast(BroadcastConfig),
    Promote(PromoteConfig),
    Flatten(FlattenConfig),
    RepeatStatic(RepeatStaticConfig),
    Printer(PrinterConfig),
    Counter(CounterConfig),
    Rotate(RotateConfig),
    ParallelHelper(ParallelHelperConfig),
    Deparallelize(DeparallelizeConfig),
    ExpandRef(ExpandRefConfig),
    RepeatRef(RepeatRefConfig),
    PromoteOuter(PromoteOuterConfig),
    Reassemble(ReassembleConfig),
    ParallelSync(ParallelSyncConfig),
    Threshold(ThresholdConfig),
    Reshape(ReshapeConfig),
    TiledReshape(TiledReshapeConfig),
    Partition(PartitionConfig),
    Parallelize(ParallelizeConfig),
    EagerMerge(EagerMergeConfig),
    Select(SelectConfig),
}
frag_enum_variants!(ReconfigurableMetaUnitConfig {
    Broadcast(BroadcastConfig) = 0,
    Promote(PromoteConfig) = 1,
    Flatten(FlattenConfig) = 2,
    RepeatStatic(RepeatStaticConfig) = 3,
    Printer(PrinterConfig) = 4,
    Counter(CounterConfig) = 5,
    Rotate(RotateConfig) = 6,
    ParallelHelper(ParallelHelperConfig) = 7,
    Deparallelize(DeparallelizeConfig) = 8,
    ExpandRef(ExpandRefConfig) = 10,
    RepeatRef(RepeatRefConfig) = 14,
    PromoteOuter(PromoteOuterConfig) = 12,
    Reassemble(ReassembleConfig) = 13,
    ParallelSync(ParallelSyncConfig) = 18,
    Threshold(ThresholdConfig) = 20,
    Reshape(ReshapeConfig) = 15,
    TiledReshape(TiledReshapeConfig) = 16,
    Partition(PartitionConfig) = 11,
    Parallelize(ParallelizeConfig) = 19,
    EagerMerge(EagerMergeConfig) = 21,
    Select(SelectConfig) = 22,
});

/// `GemmNodeConfig` — single systolic GEMM processing element.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct GemmNodeConfig {
    pub a_input_idx: usize,
    pub b_input_idx: usize,
    pub c_input_idx: usize,
    pub a_output_idx: usize,
    pub b_output_idx: usize,
    pub c_output_idx: usize,
    pub num_weight_loads: u8,
    pub size: u8,
    pub is_left: bool,
    pub is_top: bool,
}
frag_struct!(GemmNodeConfig {
    a_input_idx,
    b_input_idx,
    c_input_idx,
    a_output_idx,
    b_output_idx,
    c_output_idx,
    num_weight_loads,
    size,
    is_left,
    is_top,
});

/// `ReconfigurableMatmulUnitConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ReconfigurableMatmulUnitConfig {
    BinaryMap(BinaryMapConfig),
    GemmNode(GemmNodeConfig),
}
frag_enum_variants!(ReconfigurableMatmulUnitConfig {
    BinaryMap(BinaryMapConfig) = 0,
    GemmNode(GemmNodeConfig) = 1,
});

/// `ParallelMode` — PMU retile direction (`src/SCU/Configs.bsv`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ParallelMode {
    LinearToBlocked,
    BlockedToLinear,
}
frag_fieldless_enum!(ParallelMode {
    LinearToBlocked = 0,
    BlockedToLinear = 1,
});

/// `ParallelConfig` — PMU read-back retile shape. `n`/`m` are the number of
/// column-chunks / row-groups the logical `rows x cols` stream is retiled
/// into (`rows = m * rows_per_mgroup`, `cols = n * cols_per_chunk`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ParallelConfig {
    pub n: u16,
    pub m: u16,
    pub rows_per_mgroup: u16,
    pub cols_per_chunk: u16,
    pub mode: ParallelMode,
}
frag_struct!(ParallelConfig {
    n,
    m,
    rows_per_mgroup,
    cols_per_chunk,
    mode
});

/// `BufferizeConfig` — PMU memory-unit configuration.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct BufferizeConfig {
    pub data_input_idx: usize,
    pub rank: StopToken,
    pub storage_limit: u32,
    pub token_output_idx: usize,
    pub token_input_idx: usize,
    pub data_output_idx: usize,
    pub evict_priority: Option<u8>,
    pub accum_rank: Option<StopToken>,
    pub self_loop_repeat: u16,
    pub self_loop_promotes: bool,
    /// Read-back retile shape (`Maybe#(ParallelConfig) parallel`).
    pub parallel: Option<ParallelConfig>,
    /// t_st (logical tile stop) behavior, mirroring dfsim BufferNode flags.
    pub accum_reduces_t_st_level: bool,
    pub token_promotes_t_st_level: bool,
    /// When `true` (with `accum_rank.is_some()`), overwrite the stored tile
    /// instead of adding (PMU-backed TakeLast, t_st-free).
    pub accum_overwrite: bool,
    /// Passthrough bufferize (`passthrough=True`, `ready:True` in the BSV
    /// `MultiChipSystem` ingress): absorb the incoming stream and forward it
    /// straight to `data_output_idx` with no storage, no token round trip, and
    /// ready immediately -- the credit-less cross-chip ingress tile. Tears down
    /// (reports done) when it forwards the stream's end token.
    pub passthrough: bool,
}
frag_struct!(BufferizeConfig {
    data_input_idx,
    rank,
    storage_limit,
    token_output_idx,
    token_input_idx,
    data_output_idx,
    evict_priority,
    accum_rank,
    self_loop_repeat,
    self_loop_promotes,
    parallel,
    accum_reduces_t_st_level,
    token_promotes_t_st_level,
    accum_overwrite,
    passthrough,
});

/// `ReconfigurableMemoryUnitConfig`.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ReconfigurableMemoryUnitConfig {
    Bufferize(BufferizeConfig),
}
frag_enum_variants!(ReconfigurableMemoryUnitConfig {
    Bufferize(BufferizeConfig) = 0,
});

/// `AR_LinearCfg` (`src/SCU/Configs.bsv`) — nested-loop address-stream reader.
/// Iterates up to 8 dimensions (dim 0 slowest, matching PyTorch ordering);
/// `out_shape[d] == 0` marks dimension `d` inactive. Each emitted element's
/// `Scalar` is `sum(idx[d] * stride[d])`, and its stop token counts how many
/// trailing active dimensions are simultaneously on their last index (1 =
/// innermost dim closing, 2 = next dim out also closing, ...).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ArLinearConfig {
    pub output_idx: usize,
    pub out_shape: [u32; 8],
    pub stride: [i64; 8],
}
frag_struct!(ArLinearConfig {
    output_idx,
    out_shape,
    stride
});

/// `AW_LinearCfg` — the dual sink: drains exactly `Π(tensor_shape)` elements
/// (tensor_shape's nonzero entries multiplied together) then reports done.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AwLinearConfig {
    pub input_idx: usize,
    pub tensor_shape: [u32; 8],
}
frag_struct!(AwLinearConfig {
    input_idx,
    tensor_shape
});

/// `AR_DynCfg` — pulse-triggered address reader: waits for an incoming
/// message on `input_idx` whose stop token reaches `trigger_rank` (the
/// "pulse"), then bursts through the same N-D nested-loop address pattern as
/// `AR_Linear` (one element per cycle, no ragged support) before waiting for
/// the next pulse. The burst's last element's stop token is bumped by the
/// pulse's own `(stop_token - max(trigger_rank - 2, 0))`, and its end token
/// is set only if the pulse's own end token was set — propagating the
/// triggering stream's own loop-closing boundary upward into the burst.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ArDynamicConfig {
    pub output_idx: usize,
    pub input_idx: usize,
    pub out_shape: [u32; 8],
    pub stride: [i64; 8],
    pub trigger_rank: StopToken,
}
frag_struct!(ArDynamicConfig {
    output_idx,
    input_idx,
    out_shape,
    stride,
    trigger_rank
});

/// `AR_RandCfg` — reads one logical address per request from
/// `addr_input_idx` and expands it into a `scale_row` x `scale_col` block of
/// physical addresses (`base_addr + logical*scale_row*scale_col +
/// row*scale_col + col`), emitting one element per cycle, row-major. Stop
/// token: 1 when a row closes, 2 when the whole block closes (also the end
/// token for that block).
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ArRandomConfig {
    pub output_idx: usize,
    pub addr_input_idx: usize,
    pub base_addr: Scalar,
    pub scale_row: u32,
    pub scale_col: u32,
}
frag_struct!(ArRandomConfig {
    output_idx,
    addr_input_idx,
    base_addr,
    scale_row,
    scale_col
});

/// `AW_RandCfg` — the dual sink: for each logical address read from
/// `addr_input_idx`, drains `scale_row * scale_col` tiles from
/// `data_input_idx`; reports done once `Π(tensor_shape) * scale_row *
/// scale_col` tiles total have been drained.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AwRandomConfig {
    pub data_input_idx: usize,
    pub addr_input_idx: usize,
    pub tensor_shape: [u32; 8],
    pub scale_row: u32,
    pub scale_col: u32,
}
frag_struct!(AwRandomConfig {
    data_input_idx,
    addr_input_idx,
    tensor_shape,
    scale_row,
    scale_col
});

/// `SelectGenCfg` streams a pre-loaded table in row-major shape order.
/// Zero dimensions are padding; stop tokens count the trailing active axes
/// closed by each entry, matching the unified BSV reader.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct SelectGenConfig {
    pub output_idx: usize,
    pub tensor_shape: Vec<u32>,
    pub table: Vec<Scalar>,
    /// Numeric metadata and selector masks share the hardware's u128 reader.
    /// The Rust model keeps their payload types distinct for consumers.
    pub is_meta: bool,
}
frag_struct!(SelectGenConfig { output_idx, tensor_shape, table, is_meta });


/// `AR_ConstCfg` — rustsim's real (non-placeholder) model of the real BSV
/// `mkAR_Const` unit (`codegen_config.rs`'s `IOCfg::ARConst` doc): a source
/// that emits a *compile-time-known* config-literal `value` (e.g. a
/// `Scan`'s `ctr_max`, synthesized from `nodes::Scan.rank`, itself statically
/// known at parse time) `count` times -- once per loop invocation of the
/// `Select` reading it -- then an end token. `count` is likewise
/// compile-time-known (`nodes::Literal::count`, the product of the `Scan`'s
/// stream axes outside the scanned one), so this stays a strictly finite
/// source. Making it free-running instead (emitting unconditionally whenever
/// downstream has room, forever) was tried and is wrong: since both the value
/// and the number of invocations are compile-time-known, "how many times to
/// answer" was never actually unknowable, and a free-running version floods
/// its target's `group_skew_depth()`-sized recv buffer with thousands of
/// copies nobody will ever consume once the one real reader (`Select`) is
/// done, which saturates shared mesh bandwidth/buffers for long enough to
/// head-of-line-block unrelated real traffic -- a genuine deadlock, see
/// `full_stitched_flashattn.rs`.
///
/// Answering all `count` invocations from one unit (rather than relying on a
/// re-`reconfigure` between invocations to re-arm a single emission, which is
/// how `Counter` and friends handle repetition) is what lets a multi-
/// invocation `Scan` work under a single dispatch of its group: the whole
/// loop, all invocations of it, runs from one configuration.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct ArConstConfig {
    pub output_idx: usize,
    pub value: u16,
    /// Number of copies of `value` to emit before the end token (>= 1).
    pub count: usize,
}
frag_struct!(ArConstConfig { output_idx, value, count });

/// `ReconfigurableIOUnitConfig` — all 7 BSV sub-units ported, plus rustsim's
/// own `ArConst` (see its doc) standing in for the real hardware's separate
/// `mkAR_Const` unit.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub enum ReconfigurableIoUnitConfig {
    ArLinear(ArLinearConfig),
    AwLinear(AwLinearConfig),
    ArDynamic(ArDynamicConfig),
    ArRandom(ArRandomConfig),
    AwRandom(AwRandomConfig),
    SelectGen(SelectGenConfig),
    ArConst(ArConstConfig),
}
frag_enum_variants!(ReconfigurableIoUnitConfig {
    ArLinear(ArLinearConfig) = 0,
    AwLinear(AwLinearConfig) = 1,
    ArDynamic(ArDynamicConfig) = 2,
    ArRandom(ArRandomConfig) = 3,
    AwRandom(AwRandomConfig) = 4,
    SelectGen(SelectGenConfig) = 5,
    ArConst(ArConstConfig) = 6,
});

#[cfg(test)]
mod fragment_codec_tests {
    use super::*;
    use crate::compiler::elasticy::groups::{Io3MetaConfig, MetaChain3Config};
    use crate::compiler::elasticy::types::{ComputeType, GlobalPortID, Location, StreamID};

    fn roundtrip<T: FragmentCodec + std::fmt::Debug + PartialEq>(v: T) {
        let mut w = FragWriter::new();
        v.encode(&mut w);
        let buf = w.into_vec();
        let mut r = FragReader::new(&buf);
        assert_eq!(T::decode(&mut r), v);
    }

    #[test]
    fn primitives_and_domain_types_roundtrip() {
        roundtrip(true);
        roundtrip(false);
        roundtrip(0u8);
        roundtrip(255u8);
        roundtrip(12345u32);
        roundtrip(u32::MAX);
        roundtrip(-1i64);
        roundtrip(i64::MIN);
        roundtrip(i64::MAX);
        roundtrip(Some(7usize));
        roundtrip(None::<usize>);
        roundtrip(Opcode::SiluBf16);
        roundtrip(ComputeType::PMU);
        roundtrip(Location { x: 3, y: 9 });
        roundtrip(StreamID {
            id: 42,
            compute_type: ComputeType::IO,
        });
        roundtrip(GlobalPortID {
            sid: StreamID {
                id: 1,
                compute_type: ComputeType::CU,
            },
            pid: 2,
        });
        roundtrip(vec![1u32, 2, 3]);
        roundtrip(Vec::<u32>::new());
        roundtrip(vec![-5i64, 0, 5]);
    }

    #[test]
    fn ar_linear_config_roundtrips() {
        let mut out_shape = [0u32; 8];
        out_shape[0] = 2;
        out_shape[1] = 3;
        let mut stride = [0i64; 8];
        stride[0] = -10;
        stride[1] = 1;
        roundtrip(ArLinearConfig {
            output_idx: 5,
            out_shape,
            stride,
        });
    }

    #[test]
    fn reconfigurable_any_config_roundtrips_through_the_real_tag_and_fields() {
        let cfg = ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: StreamID {
                id: 7,
                compute_type: ComputeType::IO,
            },
            targets: [
                None,
                Some(GlobalPortID {
                    sid: StreamID {
                        id: 9,
                        compute_type: ComputeType::CU,
                    },
                    pid: 0,
                }),
                None,
                None,
            ],
            io1: Some(ReconfigurableIoUnitConfig::SelectGen(SelectGenConfig {
                output_idx: 0,
                table: vec![1, 2, 3],
                tensor_shape: vec![3, 1, 1],
                is_meta: false,
            })),
            mu1: Some(ReconfigurableMetaUnitConfig::Printer(PrinterConfig {
                input_idx: 0,
            })),
            mu2: None,
            mu3: None,
            placement: Some(Location { x: 1, y: 1 }),
            order_index: 3,
        });
        let frags = cfg.to_fragments();
        assert!(
            frags.len() > 5,
            "a real multi-field config spans several fragments"
        );
        let decoded = ReconfigurableAnyConfig::decode(&mut FragReader::new(&frags));
        match decoded {
            ReconfigurableAnyConfig::Io3Meta(c) => {
                assert_eq!(
                    c.id,
                    StreamID {
                        id: 7,
                        compute_type: ComputeType::IO
                    }
                );
                assert_eq!(c.order_index, 3);
                assert_eq!(c.placement, Some(Location { x: 1, y: 1 }));
                match c.io1 {
                    Some(ReconfigurableIoUnitConfig::SelectGen(sg)) => {
                        assert_eq!(sg.table, vec![1, 2, 3])
                    }
                    other => panic!("unexpected io1: {other:?}"),
                }
            }
            other => panic!("decoded into the wrong variant: {other:?}"),
        }
    }

    #[test]
    fn different_group_variants_use_distinct_tags() {
        let a = MetaChain3Config {
            id: StreamID {
                id: 1,
                compute_type: ComputeType::MU,
            },
            targets: [None; crate::compiler::elasticy::params::NUM_PORTS],
            mu1: None,
            mu2: None,
            mu3: None,
            placement: None,
            order_index: 0,
        };
        let frags = ReconfigurableAnyConfig::MetaChain3(a).to_fragments();
        assert_eq!(frags[0], frag_tags::META_CHAIN_3);
        match ReconfigurableAnyConfig::decode(&mut FragReader::new(&frags)) {
            ReconfigurableAnyConfig::MetaChain3(_) => {}
            other => panic!("expected MetaChain3, got {other:?}"),
        }
    }
}

#[cfg(test)]
mod frag_codec_tests {
    use super::*;

    #[test]
    fn u128_round_trips_through_fragment_codec() {
        let mut w = FragWriter::new();
        let v: u128 = 0x0123_4567_89AB_CDEF_FEDC_BA98_7654_3210;
        v.encode(&mut w);
        let buf = w.into_vec();
        assert_eq!(buf.len(), 8);
        let mut r = FragReader::new(&buf);
        assert_eq!(u128::decode(&mut r), v);
    }
}

#[cfg(test)]
mod parallel256_wire_contract {
    use super::*;
    #[test]
    fn parallel256_config_wire_roundtrip() {
        let cfg = ParallelConfig { n: 256, m: 1, rows_per_mgroup: 256, cols_per_chunk: 4, mode: ParallelMode::LinearToBlocked };
        let mut writer = FragWriter::new();
        cfg.encode(&mut writer);
        let fragments = writer.into_vec();
        let decoded = ParallelConfig::decode(&mut FragReader::new(&fragments));
        assert_eq!(decoded, cfg, "PARALLEL_CONFIG_256_WIRE_TRUNCATION");
    }
}
