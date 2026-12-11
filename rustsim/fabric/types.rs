//! Port of `src/Types.bsv` — core data types shared across the design.
//!
//! In BSV, operators receive `ChannelMessageBits = pack(ChannelMessage)` and
//! immediately `unpack` it. Since packing is a lossless identity round-trip, we
//! model messages structurally (no bit layout) — this preserves exact
//! functional behaviour while being far clearer. `ChannelMessageBits` is just
//! an alias for `ChannelMessage` here.

use super::params::{scalar_mask, TILE_SIZE, TILE_SIZE_SQUARE};
use bsv_runtime::ThreadId;

/// `Scalar` = `Int#(SCALAR_W)`. Stored canonical (sign-extended to SCALAR_W).
pub type Scalar = i64;
/// `StopToken` = `UInt#(8)`.
pub type StopToken = u8;
/// `EndToken` = `Bit#(1)` (0 or 1).
pub type EndToken = u8;
/// `TileSt` = `UInt#(8)` — the logical-tile stop token (`src/Parameters.bsv`).
/// Closes logical-tile levels, unaffected by physical churn (downtiling,
/// scatter, lane merges) that the regular [`StopToken`] tracks. Same width as
/// `StopToken`.
pub type TileSt = u8;
/// `OrderIndex` — scheduler ordering-constraint tag (`src/Scheduler/Scheduler.bsv`),
/// bounded by [`super::params::MAX_ORDER_LEVEL`].
pub type OrderIndex = u8;

/// `satSubTileSt`: saturating subtraction on [`TileSt`] (floors at 0).
pub fn sat_physical_tile_st(a: TileSt, b: TileSt) -> TileSt {
    a.saturating_sub(b)
}

/// `Tile` = TILE_SIZE x TILE_SIZE packed scalars, row-major.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct Tile {
    pub vals: [i64; TILE_SIZE_SQUARE],
}

impl Tile {
    pub fn zero() -> Self {
        Tile {
            vals: [0; TILE_SIZE_SQUARE],
        }
    }

    pub fn from_scalar(s: Scalar) -> Self {
        // `scalar_to_tile`: broadcast a scalar into every lane.
        Tile {
            vals: [scalar_mask(s); TILE_SIZE_SQUARE],
        }
    }

    fn map2(a: &Tile, b: &Tile, f: impl Fn(i64, i64) -> i64) -> Tile {
        let mut out = Tile::zero();
        for i in 0..TILE_SIZE_SQUARE {
            out.vals[i] = scalar_mask(f(a.vals[i], b.vals[i]));
        }
        out
    }
}

/// `add_tile`.
pub fn add_tile(a: &Tile, b: &Tile) -> Tile {
    Tile::map2(a, b, |x, y| x.wrapping_add(y))
}
/// `physical_tile`.
pub fn physical_tile(a: &Tile, b: &Tile) -> Tile {
    Tile::map2(a, b, |x, y| x.wrapping_sub(y))
}
/// `mul_tile`.
pub fn mul_tile(a: &Tile, b: &Tile) -> Tile {
    Tile::map2(a, b, |x, y| x.wrapping_mul(y))
}
/// `div_tile`.
pub fn div_tile(a: &Tile, b: &Tile) -> Tile {
    Tile::map2(a, b, |x, y| if y == 0 { 0 } else { x.wrapping_div(y) })
}
/// `negate_tile`.
pub fn negate_tile(a: &Tile) -> Tile {
    let mut out = Tile::zero();
    for i in 0..TILE_SIZE_SQUARE {
        out.vals[i] = scalar_mask(a.vals[i].wrapping_neg());
    }
    out
}

/// `matmul_t_tile`: a * b^T.
pub fn matmul_t_tile(a: &Tile, b: &Tile) -> Tile {
    let ts = TILE_SIZE;
    let mut out = Tile::zero();
    for i in 0..ts {
        for j in 0..ts {
            let mut sum: i64 = 0;
            for k in 0..ts {
                let av = a.vals[i * ts + k];
                let bv = b.vals[j * ts + k];
                sum = sum.wrapping_add(av.wrapping_mul(bv));
            }
            out.vals[i * ts + j] = scalar_mask(sum);
        }
    }
    out
}

/// `ComputeType`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub enum ComputeType {
    IO,
    PMU,
    MMU,
    CU,
    MU,
    Stats,
}

/// `StreamID`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct StreamID {
    pub id: u32,
    pub compute_type: ComputeType,
}

/// `GlobalPortID`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct GlobalPortID {
    pub sid: StreamID,
    pub pid: u32,
}

/// `Coords`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Coords {
    pub x: u32,
    pub y: u32,
}

/// `Location` (interconnect x,y).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct Location {
    pub x: u32,
    pub y: u32,
}

/// A row-major `width` x `height` grid of physical resources, mapping a flat
/// resource index to/from a [`Location`]. Shared by [`crate::scheduler`]
/// (resource grids) and [`crate::interconnect`] (mesh coordinates).
///
/// `origin` shifts the whole grid into a larger absolute coordinate space:
/// resource index 0 maps to `origin`, not `(0,0)`. This lets each chip in a
/// multi-chip system own a chip-local scheduler grid addressed in the shared
/// absolute coordinate space (`crate::topology`). Default origin is `(0,0)`,
/// so single-chip callers are unaffected.
#[derive(Clone, Copy, Debug)]
pub struct Grid {
    pub width: usize,
    pub height: usize,
    pub origin_x: usize,
    pub origin_y: usize,
}

impl Grid {
    pub fn new(width: usize, height: usize) -> Self {
        Grid {
            width,
            height,
            origin_x: 0,
            origin_y: 0,
        }
    }

    /// A grid whose resource index 0 maps to absolute `(origin_x, origin_y)`.
    pub fn with_origin(width: usize, height: usize, origin_x: usize, origin_y: usize) -> Self {
        Grid {
            width,
            height,
            origin_x,
            origin_y,
        }
    }

    pub fn len(&self) -> usize {
        self.width * self.height
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn idx_to_loc(&self, idx: usize) -> Location {
        Location {
            x: (idx % self.width + self.origin_x) as u32,
            y: (idx / self.width + self.origin_y) as u32,
        }
    }

    pub fn loc_to_idx(&self, loc: Location) -> Option<usize> {
        let (x, y) = (loc.x as usize, loc.y as usize);
        if x >= self.origin_x && y >= self.origin_y {
            let (lx, ly) = (x - self.origin_x, y - self.origin_y);
            if lx < self.width && ly < self.height {
                return Some(ly * self.width + lx);
            }
        }
        None
    }
}

/// `Ref` = packed location + deallocate flag.
pub type RefT = (u64, bool);

/// `Data` tagged union.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub enum Data {
    Tile(Tile),
    Ref(RefT),
    Scalar(Scalar),
    EndToken,
    /// Partition/Reassemble selector payload — a 128-bit one-hot/multi-hot
    /// mask (`MAX_PARTITION` in `params.rs`), wider than `Scalar` so it's a
    /// distinct payload kind rather than a `Scalar`.
    Mask128(u128),
}

/// One `(Data, StopToken, EndToken, TileSt)` quadruple carried by
/// `Tag_Inner`/`Tag_Data`.
pub type Triple = (Data, StopToken, EndToken, TileSt);

/// `ChannelMessageBody` — the subset of variants exercised by the ported
/// modules. Additional variants are added as later subsystems are ported.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub enum ChannelMessageBody {
    /// `Tag_Data` — external-facing triple (ingress form).
    Data(Triple),
    /// `Tag_Inner` — internal triple (pipeline form).
    Inner(Triple),
    /// `Tag_Divider`.
    Divider,
    /// `Tag_Reconfig_Fragment` — one chunk of a multi-fragment reconfiguration
    /// packet, dispatched by the [`crate::scheduler`] and reassembled by a
    /// group's `Ingress` (`src/Scheduler/Scheduler.bsv`'s fragment packing).
    ConfigFragment { idx: u8, total: u8, payload: u16 },
    /// `Tag_Request` — resolve `.id` (the port being asked about) to a
    /// physical [`Location`]; `requester` is where to send the eventual
    /// [`ChannelMessageBody::Response`] (`src/Handshake/HandshakeOutput.bsv`,
    /// `src/Scheduler/Scheduler.bsv`'s `handle_request`). `requester_pid` is
    /// the *requester's own* local egress-port index — distinct from `.id`,
    /// which names the port being resolved (the target's identity, not the
    /// asker's) — so the eventual `Response` can be routed back to the
    /// correct `OutputHandshake` even when the requester's egress-port index
    /// differs from the target's `GlobalPortID.pid`.
    Request {
        requester: Location,
        requester_pid: u32,
    },
    /// `Tag_Response` — answers a [`ChannelMessageBody::Request`] for the
    /// same `.id` with the resolved physical [`Location`]. `requester_pid` is
    /// echoed unchanged from the `Request` so the requester's `Demux` can
    /// route this to the right `OutputHandshake` by local port index, not by
    /// `.id.pid` (which names the target, not the asker)
    /// (`src/Handshake/HandshakeInput.bsv`).
    Response { loc: Location, requester_pid: u32 },
    /// Cross-chip stream **header**: names the `Location` the receiving
    /// (ingress) tile should forward this stream onward to, for the target
    /// `GlobalPortID` `gpid`. Emitted once, ahead of the data, by the
    /// upstream [`super::groups::EgressForwarder`] and consumed at the ingress
    /// node's [`crate::compiler::fabric::Demux`], which seeds the ingress's forward-port
    /// `OutputHandshake` cache with `gpid -> loc` so the ingress learns its
    /// onward *location* with **no scheduler `Request`/`Response` round trip on
    /// the data path** — that location round trip is the head-of-line block
    /// this header exists to remove. (The ingress still issues a readiness
    /// `Request` for `gpid`, proactively and off the data path, to confirm the
    /// target is live before forwarding.) It carries the location answer the
    /// ingress would otherwise have had to ask its chip-local scheduler for;
    /// because the answer is physically fixed (ingress/egress pairs are 1:1),
    /// embedding it in the stream is always correct.
    StreamTarget { gpid: GlobalPortID, loc: Location },
}

/// `ChannelMessage { body, id, thread }`.
///
/// `thread` tags the message with its thread context (register bank). Messages
/// constructed via `inner`/`data` default to thread 0; use [`ChannelMessage::with_thread`]
/// to retag. Operators copy the input message's `thread` onto their outputs.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize)]
pub struct ChannelMessage {
    pub body: ChannelMessageBody,
    pub id: GlobalPortID,
    pub thread: ThreadId,
}

/// `ChannelMessageBits` is `pack(ChannelMessage)`; structurally identical here.
pub type ChannelMessageBits = ChannelMessage;

impl ChannelMessage {
    pub fn inner(data: Data, st: StopToken, end: EndToken, t_st: TileSt, id: GlobalPortID) -> Self {
        ChannelMessage {
            body: ChannelMessageBody::Inner((data, st, end, t_st)),
            id,
            thread: 0,
        }
    }
    pub fn data(data: Data, st: StopToken, end: EndToken, t_st: TileSt, id: GlobalPortID) -> Self {
        ChannelMessage {
            body: ChannelMessageBody::Data((data, st, end, t_st)),
            id,
            thread: 0,
        }
    }

    /// Retag this message with thread context `t` (builder style).
    pub fn with_thread(mut self, t: ThreadId) -> Self {
        self.thread = t;
        self
    }
}

/// `channel_message_inner_stream_end`: true if the message is a `Tag_Inner`
/// triple whose EndToken (tpl_3) is 1.
pub fn channel_message_inner_stream_end(m: &ChannelMessage) -> bool {
    matches!(&m.body, ChannelMessageBody::Inner((_, _, e, _)) if *e == 1)
}

/// `maybe_channel_inner_stream_end`.
pub fn maybe_channel_inner_stream_end(m: &Option<ChannelMessage>) -> bool {
    m.as_ref()
        .map(channel_message_inner_stream_end)
        .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scalar_arithmetic_respects_scalar_w() {
        // With SCALAR_W=64, scalar_mask is the identity; no truncation occurs.
        let m1 = Tile::from_scalar(-1);
        let r = add_tile(&m1, &m1); // -1 + -1 = -2 (no wrap at SCALAR_W=64)
        use crate::compiler::elasticy::params::scalar_mask;
        assert_eq!(r.vals[0], scalar_mask(-2));
    }

    #[test]
    fn inner_stream_end_detection() {
        let id = GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: ComputeType::MU,
            },
            pid: 0,
        };
        let m = ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, id);
        assert!(channel_message_inner_stream_end(&m));
        let m2 = ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 0, 0, id);
        assert!(!channel_message_inner_stream_end(&m2));
    }

    #[test]
    fn request_and_response_variants_round_trip() {
        let id = GlobalPortID {
            sid: StreamID {
                id: 7,
                compute_type: ComputeType::CU,
            },
            pid: 1,
        };
        let requester = Location { x: 2, y: 3 };
        let resolved = Location { x: 5, y: 6 };

        let req = ChannelMessage {
            body: ChannelMessageBody::Request {
                requester,
                requester_pid: 2,
            },
            id,
            thread: 0,
        };
        let resp = ChannelMessage {
            body: ChannelMessageBody::Response {
                loc: resolved,
                requester_pid: 2,
            },
            id,
            thread: 0,
        };

        match req.body {
            ChannelMessageBody::Request {
                requester: r,
                requester_pid,
            } => {
                assert_eq!(r, requester);
                assert_eq!(requester_pid, 2);
            }
            other => panic!("unexpected body: {other:?}"),
        }
        match resp.body {
            ChannelMessageBody::Response { loc, requester_pid } => {
                assert_eq!(loc, resolved);
                assert_eq!(requester_pid, 2);
            }
            other => panic!("unexpected body: {other:?}"),
        }
        assert_eq!(req.id, id);
        assert_eq!(resp.id, id);
    }
}
