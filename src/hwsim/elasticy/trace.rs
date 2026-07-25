//! Opt-in interconnect delivery trace, for debugging deadlocks/stalls.
//!
//! Captures every packet the [`super::interconnect::Mesh`] delivers to a
//! destination node (`Mesh::eval`'s `OutPort::Deliver` admission — the point
//! `loc == pkt.target`, i.e. the terminal hop), cycle-stamped. This covers
//! every [`super::types::ChannelMessageBody`] kind — Data/Inner payloads,
//! `Request`/`Response` resolution traffic, and `ConfigFragment` bursts — so
//! it can show not just where data flow stalls but where a `ready=false`
//! stream's configuration or resolution handshake never completes.
//!
//! Disabled by default: [`super::interconnect::Mesh::build`] carries no
//! [`Tracer`], so existing examples/tests pay no cost. Opt in via
//! [`super::interconnect::Mesh::build_with_tracer`] /
//! [`super::fabric::Fabric::build_traced_with_grids`].

use super::types::{ChannelMessage, Location};
use std::cell::{Cell, Ref, RefCell};
use std::io;
use std::rc::Rc;

/// One packet delivered to its destination node, cycle-stamped.
#[derive(Clone, Debug, serde::Serialize)]
pub struct TraceEvent {
    pub cycle: u64,
    pub to: Location,
    pub msg: ChannelMessage,
}

/// One packet injected from a source group/port, cycle-stamped.
#[derive(Clone, Debug, serde::Serialize)]
pub struct InjectEvent {
    pub tick: u64,
    pub src_group: u32,
    pub src_port: u32,
    pub msg: ChannelMessage,
}

/// One packet delivered to a destination group/port, cycle-stamped.
#[derive(Clone, Debug, serde::Serialize)]
pub struct DeliverEvent {
    pub tick: u64,
    pub dst_group: u32,
    pub dst_port: u32,
    pub msg: ChannelMessage,
}

/// Records [`TraceEvent`]s as the simulation runs. Owns its own cycle
/// counter rather than reaching into [`bsv_runtime::Simulation`]: `Module::eval`
/// takes no cycle argument, but `Mesh::eval` runs exactly once per
/// `Simulation::tick()`, so ticking this counter once per `Mesh::eval` call
/// keeps it in lockstep with `Simulation::cycle()` with zero coupling between
/// the two (the log doesn't need to know how it was produced).
pub struct Tracer {
    events: RefCell<Vec<TraceEvent>>,
    cycle: Cell<u64>,
    injections: RefCell<Vec<InjectEvent>>,
    deliveries: RefCell<Vec<DeliverEvent>>,
}

impl Tracer {
    pub fn new() -> Rc<Tracer> {
        Rc::new(Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
            injections: RefCell::new(Vec::new()),
            deliveries: RefCell::new(Vec::new()),
        })
    }

    /// Advance the tracer's own cycle counter by one. Call once per
    /// `Mesh::eval()`.
    pub fn tick(&self) {
        self.cycle.set(self.cycle.get() + 1);
    }

    /// Record a packet delivered to `to` at the current cycle.
    pub fn record(&self, to: Location, msg: &ChannelMessage) {
        self.events.borrow_mut().push(TraceEvent {
            cycle: self.cycle.get(),
            to,
            msg: msg.clone(),
        });
    }

    /// Record a packet injected from a source group/port at the current cycle.
    pub fn record_inject(&self, src_group: u32, src_port: u32, msg: &ChannelMessage) {
        self.injections.borrow_mut().push(InjectEvent {
            tick: self.cycle.get(),
            src_group,
            src_port,
            msg: msg.clone(),
        });
    }

    /// Record a packet delivered to a destination group/port at the current cycle.
    pub fn record_deliver(&self, dst_group: u32, dst_port: u32, msg: &ChannelMessage) {
        self.deliveries.borrow_mut().push(DeliverEvent {
            tick: self.cycle.get(),
            dst_group,
            dst_port,
            msg: msg.clone(),
        });
    }

    /// Borrow the events recorded so far (does not clone or disturb ongoing
    /// recording -- safe to call mid-run for a partial/incremental log).
    pub fn events(&self) -> Ref<'_, Vec<TraceEvent>> {
        self.events.borrow()
    }

    /// Borrow the injections recorded so far.
    pub fn injections(&self) -> Ref<'_, Vec<InjectEvent>> {
        self.injections.borrow()
    }

    /// Borrow the deliveries recorded so far.
    pub fn deliveries(&self) -> Ref<'_, Vec<DeliverEvent>> {
        self.deliveries.borrow()
    }
}

impl Default for Tracer {
    fn default() -> Self {
        Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
            injections: RefCell::new(Vec::new()),
            deliveries: RefCell::new(Vec::new()),
        }
    }
}

/// Write `{dag, trace}` to `path` as JSON, borrowing both (cheap enough to
/// call repeatedly -- e.g. once per checkpoint -- so a manual kill mid-run
/// still leaves a valid, loadable partial log).
pub fn write_log(path: &str, dag: &super::viz::DagManifest, tracer: &Tracer) -> io::Result<()> {
    #[derive(serde::Serialize)]
    struct LogRef<'a> {
        dag: &'a super::viz::DagManifest,
        trace: &'a [TraceEvent],
    }
    let events = tracer.events();
    let log = LogRef {
        dag,
        trace: &events,
    };
    let file = std::fs::File::create(path)?;
    serde_json::to_writer_pretty(file, &log)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::elasticy::types::{ComputeType, Data, GlobalPortID, StreamID, Tile};

    fn msg(v: i64) -> ChannelMessage {
        ChannelMessage::data(
            Data::Tile(Tile::from_scalar(v)),
            0,
            1,
            0,
            GlobalPortID {
                sid: StreamID {
                    id: 0,
                    compute_type: ComputeType::CU,
                },
                pid: 0,
            },
        )
    }

    #[test]
    fn records_events_with_cycle_stamps() {
        let tracer = Tracer::new();
        tracer.tick(); // cycle 1
        tracer.record(Location { x: 1, y: 2 }, &msg(7));
        tracer.tick(); // cycle 2
        tracer.record(Location { x: 3, y: 4 }, &msg(9));

        let events = tracer.events();
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].cycle, 1);
        assert_eq!(events[0].to, Location { x: 1, y: 2 });
        assert_eq!(events[1].cycle, 2);
        assert_eq!(events[1].to, Location { x: 3, y: 4 });
    }

    #[test]
    fn json_round_trips_through_serde_value() {
        let tracer = Tracer::new();
        tracer.tick();
        tracer.record(Location { x: 0, y: 0 }, &msg(42));

        let value = serde_json::to_value(&*tracer.events()).unwrap();
        let arr = value.as_array().unwrap();
        assert_eq!(arr.len(), 1);
        assert_eq!(arr[0]["cycle"], 1);
        assert_eq!(arr[0]["to"]["x"], 0);
    }

    #[test]
    fn records_inject_events_with_cycle_stamps() {
        let tracer = Tracer::new();
        let test_msg = msg(7);

        tracer.tick(); // cycle 1
        tracer.record_inject(3, 0, &test_msg);
        tracer.tick(); // cycle 2
        tracer.record_inject(5, 1, &test_msg);

        let injections = tracer.injections();
        assert_eq!(injections.len(), 2);
        assert_eq!(injections[0].tick, 1);
        assert_eq!(injections[0].src_group, 3);
        assert_eq!(injections[0].src_port, 0);
        assert_eq!(injections[1].tick, 2);
        assert_eq!(injections[1].src_group, 5);
        assert_eq!(injections[1].src_port, 1);
    }

    #[test]
    fn records_deliver_events_with_cycle_stamps() {
        let tracer = Tracer::new();
        let test_msg = msg(7);

        tracer.tick(); // cycle 1
        tracer.record_deliver(7, 2, &test_msg);

        let deliveries = tracer.deliveries();
        assert_eq!(deliveries.len(), 1);
        assert_eq!(deliveries[0].tick, 1);
        assert_eq!(deliveries[0].dst_group, 7);
        assert_eq!(deliveries[0].dst_port, 2);
    }
}
