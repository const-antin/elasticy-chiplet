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
use std::io::{self, Write};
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

/// Unified event enum for serialization to JSONL.
#[derive(serde::Serialize)]
#[serde(tag = "dir")]
enum LogEvent<'a> {
    #[serde(rename = "send")]
    Send {
        tick: u64,
        to: Location,
        msg: &'a ChannelMessage,
    },
    #[serde(rename = "inject")]
    Inject {
        tick: u64,
        src_group: u32,
        src_port: u32,
        msg: &'a ChannelMessage,
    },
    #[serde(rename = "deliver")]
    Deliver {
        tick: u64,
        dst_group: u32,
        dst_port: u32,
        msg: &'a ChannelMessage,
    },
}

/// Write DAG manifest and trace events (existing and new inject/deliver) to files.
///
/// Writes:
/// - DAG to `<path>.json` (or configured via env var)
/// - Trace events to `<path>.jsonl` (or configured via env var)
pub fn write_log(dag_path: &str, dag: &super::viz::DagManifest, tracer: &Tracer) -> io::Result<()> {
    // Write DAG manifest
    let dag_file = std::fs::File::create(dag_path)?;
    serde_json::to_writer_pretty(dag_file, dag)?;

    // Determine trace output file from env var or derive from dag_path
    let trace_path = std::env::var("HWSIM_ELASTICY_TRACE_FILE")
        .unwrap_or_else(|_| {
            dag_path
                .strip_suffix(".json")
                .map(|s| format!("{}_trace.jsonl", s))
                .unwrap_or_else(|| format!("{}.jsonl", dag_path))
        });

    // Write trace events to JSONL
    let trace_file = std::fs::File::create(&trace_path)?;
    let mut writer = std::io::BufWriter::new(trace_file);

    // Write existing events (delivered messages)
    for event in tracer.events().iter() {
        let log_event = LogEvent::Send {
            tick: event.cycle,
            to: event.to,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }

    // Write inject events
    for event in tracer.injections().iter() {
        let log_event = LogEvent::Inject {
            tick: event.tick,
            src_group: event.src_group,
            src_port: event.src_port,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }

    // Write deliver events
    for event in tracer.deliveries().iter() {
        let log_event = LogEvent::Deliver {
            tick: event.tick,
            dst_group: event.dst_group,
            dst_port: event.dst_port,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }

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

    #[test]
    fn writes_inject_deliver_events_to_jsonl() {
        use std::fs;
        use std::io::BufRead;

        let tracer = Tracer::new();
        let test_msg = msg(42);

        tracer.tick(); // cycle 1
        tracer.record_inject(10, 0, &test_msg);
        tracer.tick(); // cycle 2
        tracer.record_deliver(11, 1, &test_msg);

        // Use a temporary file for testing
        let test_dir = std::env::temp_dir();
        let test_path = test_dir.join("elasticy_test_trace.json");
        let test_path_str = test_path.to_string_lossy();

        // Write the log
        let dag = super::super::viz::DagManifest {
            nodes: Vec::new(),
        };
        write_log(&test_path_str, &dag, &tracer).expect("Failed to write log");

        // Verify trace file was created and contains expected content
        let trace_path = test_dir.join("elasticy_test_trace_trace.jsonl");
        assert!(
            trace_path.exists(),
            "Trace file not created at {:?}",
            trace_path
        );

        // Read the JSONL file and verify content
        let file = fs::File::open(&trace_path).expect("Failed to open trace file");
        let reader = std::io::BufReader::new(file);
        let lines: Vec<String> = reader.lines().map(|l| l.unwrap()).collect();

        // Verify at least 2 lines (inject and deliver)
        assert!(
            lines.len() >= 2,
            "Expected at least 2 lines, got {}",
            lines.len()
        );

        // Verify first line contains inject event with src_group 10
        assert!(
            lines[0].contains("\"inject\""),
            "First line should contain inject: {}",
            lines[0]
        );
        assert!(
            lines[0].contains("\"src_group\":10"),
            "First line should contain src_group:10: {}",
            lines[0]
        );

        // Verify second line contains deliver event with dst_group 11
        assert!(
            lines[1].contains("\"deliver\""),
            "Second line should contain deliver: {}",
            lines[1]
        );
        assert!(
            lines[1].contains("\"dst_group\":11"),
            "Second line should contain dst_group:11: {}",
            lines[1]
        );

        // Clean up test files
        let _ = fs::remove_file(&test_path);
        let _ = fs::remove_file(&trace_path);
    }
}
