//! Runtime mesh composition using reusable Bluesim nodes and abortable DAM epochs.
use crate::fabric_bandwidth::Budget;
use crate::fabric_mesh::{links, Geometry};
use crate::node_worker::{NodeWorker, CACHE_SEAM_LANES};
use anyhow::{bail, ensure, Context, Result};
use dam::channel::{ChannelElement, EnqueueStatus, PeekResult, Receiver, Sender};
use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
use dam::structures::{Time, TimeManager};
use dam::types::DAMType;
use dam::utility_contexts::FunctionContext;
use serde::{Deserialize, Serialize};
use std::any::Any;
use std::fs;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Instant;

fn one() -> u32 {
    1
}
fn max_cycles() -> u64 {
    1_000_000
}
fn epoch_cycles() -> u64 {
    256
}
fn quiet_cycles() -> u64 {
    20
}
/// One node of a design-driven fabric: which model to launch, where the node
/// sits in the chip's absolute coordinates, and how large it is. Nodes of a
/// design differ in size, so none of this can be derived from GRID_N.
#[derive(Clone, Deserialize)]
struct NodePlan {
    model: PathBuf,
    x: usize,
    y: usize,
    width: usize,
    height: usize,
    #[serde(default)]
    class: Option<String>,
    /// The node's slice origin in the chip's PMU neighbor grid, and which
    /// neighbours exist across its spill seams (bit 0 left, 1 right, 2 top,
    /// 3 bottom). Zero for chiplets and for models without spill lanes.
    #[serde(default)]
    spill_origin: [u32; 2],
    #[serde(default)]
    spill_peers: u32,
    #[serde(default)]
    chiplet_origin: Option<[u32;2]>,
    #[serde(default)]
    chiplet: Option<usize>,
}
#[derive(Clone, Deserialize)]
struct Config {
    #[serde(default)]
    read_phase_priority: bool,
    #[serde(default)]
    composition: Option<crate::composition::Composition>,
    grid_x: usize,
    grid_y: usize,
    grid_n: usize,
    #[serde(default)]
    model: Option<PathBuf>,
    /// Design-driven plan. When present it replaces the uniform GRID_N geometry:
    /// the backend derives it from the design's tile map and partition, so the
    /// runtime never re-implements that arithmetic.
    #[serde(default)]
    nodes: Vec<NodePlan>,
    /// Directed (source node, source lane, destination node, destination lane).
    #[serde(default)]
    links: Vec<(usize, usize, usize, usize)>,
    #[serde(default)]
    design: Option<String>,
    #[serde(default)]
    design_mode: Option<String>,
    instructions: PathBuf,
    data_dir: PathBuf,
    run_dir: PathBuf,
    #[serde(default = "one")]
    credits: u32,
    #[serde(default = "one")]
    period: u32,
    #[serde(default)]
    bypass: bool,
    /// Visibility delay of a DAM boundary FIFO, in hardware cycles.
    #[serde(default = "one")]
    fifo_latency_cycles: u32,
    #[serde(default = "max_cycles")]
    max_cycles: u64,
    #[serde(default = "epoch_cycles")]
    epoch_cycles: u64,
    #[serde(default = "quiet_cycles")]
    quiet_cycles: u64,
    /// Optional minimum cycle before broadcasting `sys.start` (opcode 2).
    /// Lets hardware reset scrub loops (e.g. PMU v2p/ec BRAM initialization)
    /// finish before the workload begins so startup init does not skew
    /// steady-state throughput measurements.
    #[serde(default)]
    min_start_cycle: u64,
    /// Chip-wide off-chip refill per cycle, defaulting to the hardware's
    /// OFFCHIP_READ/WRITE_REFILL_PER_CYCLE. Exposed so a sweep can throttle the
    /// single pool and show the bound actually binds: at the stock rate this
    /// fabric's workloads never approach one chip's bandwidth.
    #[serde(default = "offchip_read_refill")]
    offchip_read_refill: u32,
    #[serde(default = "offchip_write_refill")]
    offchip_write_refill: u32,
    #[serde(default = "offchip_refill_period")]
    offchip_refill_period: u64,
}
fn offchip_refill_period() -> u64 {
    1
}
fn offchip_read_refill() -> u32 {
    2
}
fn offchip_write_refill() -> u32 {
    1
}
#[derive(Clone, Deserialize)]
struct Model {
    #[serde(default)]
    composition_abi: Option<u32>,
    #[serde(default)]
    credit_lane: Option<usize>,
    #[serde(default)]
    credit_clients: usize,
    #[serde(default)]
    phased_read_clients: Option<usize>,
    #[serde(default)]
    phased_program: bool,
    #[serde(default)]
    composed_service: Option<String>,
    /// Absent for design-built models, whose shape comes from a tile map.
    #[serde(default)]
    grid_n: Option<usize>,
    #[serde(default)]
    node_class: Option<String>,
    width: usize,
    height: usize,
    lanes: usize,
    data_words: usize,
    config_words: usize,
    protocol_version: u32,
    #[serde(default)]
    transport_mode: u32,
    #[serde(default)]
    data_bits: u32,
    #[serde(default)]
    control_bits: u32,
    #[serde(default)]
    data_vcs: u32,
    #[serde(default)]
    data_depth: u32,
    #[serde(default)]
    control_depth: u32,
    #[serde(default)]
    skid_slots: u32,
    #[serde(default)]
    grid_x: usize,
    #[serde(default)]
    grid_y: usize,
    #[serde(default)]
    spill_width: usize,
    #[serde(default)]
    spill_height: usize,
}
/// Chip-wide off-chip credit pool, shared by every DAM node.
///
/// One chip has one off-chip interface. Each `ModernHeteroSystem` used to
/// instantiate its own token bucket, so a `CHIPS_X * CHIPS_Y` run had that many
/// independent pools and aggregate off-chip bandwidth scaled with the node
/// count -- 16x on the 4x4 fabric (GH #49). This replaces them with a single
/// bucket arbitrated here.
///
/// Nodes advance independently inside an epoch, so the pool rendezvouses every
/// cycle: each node deposits its wants, the last arrival arbitrates for all of
/// them, and everyone reads its grants. Round-robin across a flattened client
/// list gives the same fairness the in-node arbiter had, now chip-wide.
struct OffChipPool {
    state: Mutex<PoolState>,
    ready: Condvar,
    nodes: usize,
    read_refill: u32,
    write_refill: u32,
    read_max: u32,
    write_max: u32,
    /// Refill every `period` cycles, so rates below one credit per cycle are
    /// expressible. Needed to make the bound bind: at the stock rate these
    /// workloads use ~10% of one chip and the cap never engages.
    period: u64,
}
struct PoolState {
    cycle: u64,
    arrived: usize,
    read_wants: Vec<[u32; 8]>,
    write_wants: Vec<[u32; 8]>,
    read_phases: Vec<Vec<u8>>,
    grants: Vec<[u32; 16]>,
    read_pool: u32,
    write_pool: u32,
    read_rr: usize,
    write_rr: usize,
    read_grants: u64,
    write_grants: u64,
    failed: bool,
}

impl OffChipPool {
    fn new(nodes: usize, read_refill: u32, write_refill: u32, read_max: u32, write_max: u32, period: u64) -> Self {
        Self {
            state: Mutex::new(PoolState {
                cycle: 0,
                arrived: 0,
                read_phases: vec![Vec::new(); nodes],
                read_wants: vec![[0; 8]; nodes],
                write_wants: vec![[0; 8]; nodes],
                grants: vec![[0; 16]; nodes],
                read_pool: read_max,
                write_pool: write_max,
                read_rr: 0,
                write_rr: 0,
                read_grants: 0,
                write_grants: 0,
                failed: false,
            }),
            ready: Condvar::new(),
            nodes,
            read_refill,
            write_refill,
            read_max,
            write_max,
            period: period.max(1),
        }
    }

    /// Deposit this node's wants for `cycle` and return its grants once every
    /// node has reported. Returns zero grants if the run is being torn down, so
    /// a failing peer cannot wedge the others here.
    fn exchange(&self, index: usize, cycle: u64, reads: u8, writes: u8) -> u32 {
        let mut r=[0;8];let mut w=[0;8];r[0]=u32::from(reads);w[0]=u32::from(writes);
        let g=self.exchange_wide(index,cycle,r,w);
        g[0] | (g[8]<<8)
    }

    fn exchange_wide(&self, index: usize, cycle: u64, read_wants: [u32; 8], write_wants: [u32; 8]) -> [u32; 16] {
        self.exchange_ranked(index, cycle, read_wants, write_wants, &[])
    }

    fn exchange_ranked(&self, index: usize, cycle: u64, read_wants: [u32; 8],
                       write_wants: [u32; 8], phases: &[u8]) -> [u32; 16] {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        while state.cycle != cycle && !state.failed {
            // A node reached the next cycle before the previous round closed.
            state = self.ready.wait(state).unwrap_or_else(|p| p.into_inner());
        }
        if state.failed {
            return [0; 16];
        }
        let current = &mut state.read_phases[index];
        current.clear();
        current.extend_from_slice(phases);
        state.read_wants[index] = read_wants;
        state.write_wants[index] = write_wants;
        state.arrived += 1;
        if state.arrived == self.nodes {
            self.arbitrate(&mut state);
            state.arrived = 0;
            state.cycle = cycle + 1;
            self.ready.notify_all();
            return state.grants[index];
        }
        let want_cycle = cycle;
        while state.cycle == want_cycle && !state.failed {
            state = self.ready.wait(state).unwrap_or_else(|p| p.into_inner());
        }
        if state.failed { [0; 16] } else { state.grants[index] }
    }

    /// Independent read/write round-robin over (node, client) pairs. Each
    /// direction debits its shared bucket and advances only on its own grants.
    fn arbitrate(&self, state: &mut PoolState) {
        if state.cycle % self.period == 0 {
            state.read_pool = (state.read_pool + self.read_refill).min(self.read_max);
            state.write_pool = (state.write_pool + self.write_refill).min(self.write_max);
        }
        for g in state.grants.iter_mut() {
            *g = [0; 16];
        }
        let slots = self.nodes * 256;
        while state.read_pool > 0 {
            // Lowest original graph phase wins. Among equal phases use the
            // circular distance from the previous winner, including across nodes.
            let mut winner = None;
            for (node, words) in state.read_wants.iter().enumerate() {
                for (word, &wants) in words.iter().enumerate() {
                    let mut pending = wants & !state.grants[node][word];
                    while pending != 0 {
                        let bit = pending.trailing_zeros() as usize;
                        pending &= pending - 1;
                        let client = word * 32 + bit;
                        let slot = node * 256 + client;
                        let phase = state.read_phases[node].get(client).copied().unwrap_or(255);
                        let key = (phase, (slot + slots - state.read_rr) % slots, slot);
                        if winner.is_none_or(|previous| key < previous) {
                            winner = Some(key);
                        }
                    }
                }
            }
            let Some((_, _, slot)) = winner else { break };
            let (node, client) = (slot / 256, slot % 256);
            state.grants[node][client / 32] |= 1 << (client % 32);
            state.read_pool -= 1;
            state.read_grants += 1;
            state.read_rr = (slot + 1) % slots;
        }
        let start = state.write_rr;
        let mut next_rr = start;
        for k in 0..slots {
            let slot = (start + k) % slots;
            let (node, client) = (slot / 256, slot % 256);
            if state.write_pool == 0 {
                break;
            }
            if state.write_wants[node][client / 32] >> (client % 32) & 1 == 1 {
                state.write_pool -= 1;
                state.grants[node][8 + client / 32] |= 1 << (client % 32);
                state.write_grants += 1;
                next_rr = (slot + 1) % slots;
            }
        }
        state.write_rr = next_rr;
    }

    /// Release every waiter so a failing node cannot leave peers blocked.
    fn abort(&self) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.failed = true;
        self.ready.notify_all();
    }

    /// Grants issued, plus the number of completed rendezvous rounds. The
    /// round count is what an achieved rate must be divided by: it is the
    /// window the bucket refilled over, not the run's cycle count.
    fn totals(&self) -> (u64, u64, u64) {
        let state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        (state.read_grants, state.write_grants, state.cycle)
    }
}

/// Releases everyone waiting at the pool rendezvous when a node's context
/// leaves, however it leaves. Without this an erroring node strands its peers
/// in the condvar, where the epoch's abort check cannot reach them.
struct PoolGuard(Vec<Arc<OffChipPool>>);
impl Drop for PoolGuard {
    fn drop(&mut self) {
        for pool in &self.0 {
            pool.abort();
        }
    }
}

#[derive(Clone, Debug, Default)]
struct Control {
    opcode: u32,
    config: Vec<u32>,
}
impl DAMType for Control {
    fn dam_size(&self) -> usize {
        32 + 32 * self.config.len()
    }
}
#[derive(Clone, Debug, Default)]
struct Flit(Vec<u32>);
impl DAMType for Flit {
    fn dam_size(&self) -> usize {
        32 * self.0.len()
    }
}

#[derive(Debug, Serialize)]
struct NodeReport {
    index: usize,
    pid: u32,
    x_offset: usize,
    y_offset: usize,
    configs_written: usize,
    start_cycle: u64,
    simulated_cycles: u64,
    location_acknowledged: bool,
    /// Initial two statuses only; the run does not retain unbounded cycle traces.
    status: Vec<u32>,
    last_status: u32,
    sent: u64,
    received: u64,
    /// Of `sent`, flits on PMU spill lanes (after every transport lane).
    spill_sent: u64,
    /// Beats this node sent on cache seam lanes (cache backend only).
    cache_sent: u64,
    full_port_cycles: u64,
    pending_polls: u64,
}
#[derive(Serialize)]
struct Report {
    grid: (usize, usize),
    grid_n: usize,
    /// Chip-wide off-chip grants actually issued, and the pool that bounded
    /// them. Zero pool fields mean per-node buckets (chiplet mode).
    offchip_read_grants: u64,
    offchip_write_grants: u64,
    offchip_pool_cycles: u64,
    offchip_read_refill: u32,
    offchip_write_refill: u32,
    design: Option<String>,
    design_mode: Option<String>,
    channel_depth: usize,
    fifo_latency_cycles: u32,
    feedback_channel_depth: usize,
    host_ticks_per_cycle: u64,
    transport_mode: u32,
    directed_channels: usize,
    instructions: usize,
    simulated_cycles: u64,
    global_done_cycle: u64,
    execution_cycles: u64,
    start_cycle: u64,
    observed_quiet_cycles: u64,
    wall_seconds: f64,
    boundary_transfers: u64,
    spill_transfers: u64,
    cache_transfers: u64,
    credits: u32,
    period: u32,
    bypass: bool,
    nodes: Vec<NodeReport>,
    completion_contract: &'static str,
}

#[derive(Clone, Copy, Debug, Default)]
struct Activity {
    finished_idle: bool,
    sent: u64,
    received: u64,
}
struct EpochState {
    begin: u64,
    slots: Vec<Option<Vec<Activity>>>,
    outstanding: i128,
    quiet_begin: Option<u64>,
    stopped: bool,
    error: Option<String>,
}
struct Epochs {
    state: Mutex<EpochState>,
    changed: Condvar,
    aborted: AtomicBool,
    start: u64,
    max_cycles: u64,
    quiet_cycles: u64,
}
impl Epochs {
    fn new(nodes: usize, start: u64, max_cycles: u64, quiet_cycles: u64) -> Self {
        Self {
            state: Mutex::new(EpochState {
                begin: 0,
                slots: (0..nodes).map(|_| None).collect(),
                outstanding: 0,
                quiet_begin: None,
                stopped: false,
                error: None,
            }),
            changed: Condvar::new(),
            aborted: AtomicBool::new(false),
            start,
            max_cycles,
            quiet_cycles,
        }
    }
    fn abort(&self, error: String) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if state.error.is_none() {
            state.error = Some(error);
        }
        self.aborted.store(true, Ordering::Release);
        self.changed.notify_all();
    }
    fn check(&self) -> Result<()> {
        if self.aborted.load(Ordering::Acquire) {
            let state = self.state.lock().unwrap_or_else(|p| p.into_inner());
            bail!("{}", state.error.as_deref().unwrap_or("fabric aborted"));
        }
        Ok(())
    }
    /// Call only after publishing time begin+len. No participant requires a peer
    /// to advance beyond that boundary in order to finish this epoch.
    fn arrive(&self, index: usize, begin: u64, activities: Vec<Activity>) -> Result<bool> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(error) = &state.error {
            bail!("{error}");
        }
        ensure!(
            state.begin == begin && state.slots[index].is_none(),
            "invalid epoch arrival"
        );
        let len = activities.len();
        ensure!(len > 0, "empty epoch");
        state.slots[index] = Some(activities);
        if state.slots.iter().all(Option::is_some) {
            ensure!(
                state.slots.iter().all(|s| s.as_ref().unwrap().len() == len),
                "epoch lengths differ"
            );
            for offset in 0..len {
                let mut finished_idle = true;
                let mut sent = 0u64;
                let mut received = 0u64;
                for entry in &state.slots {
                    let a = entry.as_ref().unwrap()[offset];
                    finished_idle &= a.finished_idle;
                    sent += a.sent;
                    received += a.received;
                }
                state.outstanding += i128::from(sent) - i128::from(received);
                ensure!(state.outstanding >= 0, "boundary receives exceeded sends");
                let cycle = begin + offset as u64;
                if cycle > self.start
                    && finished_idle
                    && sent == 0
                    && received == 0
                    && state.outstanding == 0
                {
                    state.quiet_begin.get_or_insert(cycle);
                } else {
                    state.quiet_begin = None;
                }
            }
            state.begin += len as u64;
            state.stopped = state
                .quiet_begin
                .map(|q| state.begin - q >= self.quiet_cycles)
                .unwrap_or(false);
            if !state.stopped && state.begin >= self.max_cycles {
                state.error = Some(format!(
                    "fabric did not complete within {} cycles",
                    self.max_cycles
                ));
                self.aborted.store(true, Ordering::Release);
            }
            for slot in &mut state.slots {
                *slot = None;
            }
            self.changed.notify_all();
        } else {
            while state.begin == begin && state.error.is_none() {
                state = self.changed.wait(state).unwrap_or_else(|p| p.into_inner());
            }
        }
        if let Some(error) = &state.error {
            bail!("{error}");
        }
        Ok(state.stopped)
    }
    fn completion(&self) -> Result<(u64, u64)> {
        self.check()?;
        let state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        ensure!(state.stopped, "fabric stopped without completion");
        Ok((
            state.begin,
            state.quiet_begin.context("missing completion cycle")?,
        ))
    }
}

fn panic_message(payload: Box<dyn Any + Send>) -> String {
    if let Some(message) = payload.downcast_ref::<String>() {
        message.clone()
    } else if let Some(message) = payload.downcast_ref::<&str>() {
        (*message).into()
    } else {
        "unknown panic".into()
    }
}
fn checked_context(
    time: &mut TimeManager,
    epochs: &Epochs,
    name: &str,
    body: impl FnOnce(&mut TimeManager) -> Result<()>,
) {
    let result = catch_unwind(AssertUnwindSafe(|| body(time)));
    match result {
        Ok(Ok(())) => (),
        Ok(Err(error)) => epochs.abort(format!("{name}: {error:#}")),
        Err(error) => epochs.abort(format!("{name} panicked: {}", panic_message(error))),
    }
    // Release DAM progress waiters even if this context failed before a boundary.
    time.cleanup();
}
fn available(
    sender: &Sender<Flit>,
    time: &TimeManager,
    epochs: &Epochs,
    polls: &mut u64,
) -> Result<bool> {
    loop {
        epochs.check()?;
        match sender.enqueue_status(time) {
            EnqueueStatus::Ready => return Ok(true),
            EnqueueStatus::Full => return Ok(false),
            EnqueueStatus::Closed => bail!("neighbor channel closed before collective completion"),
            EnqueueStatus::Pending => {
                *polls += 1;
                std::thread::yield_now();
            }
        }
    }
}
// Standalone decoder ROM capacity, including its count header. DAM streams
// larger programs directly and supplies an empty image to that unused ROM.
const FILE_DECODER_CAPACITY: usize = 1024;

fn instructions(path: &Path, words: usize) -> Result<Vec<Vec<u32>>> {
    let text = fs::read_to_string(path)?;
    let lines: Vec<_> = text
        .lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    ensure!(!lines.is_empty(), "empty instruction file");
    let count = u32::from_str_radix(lines[0], 16).context("instruction count")? as usize;
    ensure!(
        lines.len() - 1 == count,
        "invalid instruction count/length"
    );
    lines[1..]
        .iter()
        .map(|line| {
            ensure!(
                line.is_ascii() && line.bytes().all(|b| b.is_ascii_hexdigit()),
                "invalid instruction hex"
            );
            ensure!(line.len() <= words * 8, "instruction exceeds model ABI");
            let mut packed = Vec::new();
            let mut end = line.len();
            while end > 0 {
                let begin = end.saturating_sub(8);
                packed.push(u32::from_str_radix(&line[begin..end], 16)?);
                end = begin;
            }
            packed.resize(words, 0);
            Ok(packed)
        })
        .collect()
}
/// DAM streams configurations through the hardware sys.write_config method. The system's
/// standalone file decoder is still instantiated, but must not load that stream
/// into its smaller ROM. Give workers an empty ROM image while retaining every
/// other input asset. Keep this view in the run artifacts, including new outputs.
fn streamed_worker_data(data_dir: &Path, run_dir: &Path) -> Result<PathBuf> {
    let source = fs::canonicalize(data_dir)?;
    let mut index = 0;
    let view = loop {
        let candidate = run_dir.join(format!("node-data-{index}"));
        match fs::create_dir(&candidate) {
            Ok(()) => break candidate,
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => index += 1,
            Err(error) => return Err(error).context("creating streamed-worker data view"),
        }
    };
    let canonical_view = fs::canonicalize(&view)?;
    for entry in fs::read_dir(&source)? {
        let entry = entry?;
        if entry.file_name() == "instructions.hex" || entry.path() == canonical_view {
            continue;
        }
        std::os::unix::fs::symlink(entry.path(), view.join(entry.file_name()))?;
    }
    fs::write(view.join("instructions.hex"), "00000000\n")?;
    Ok(view)
}

/// How long a lane must be refused, or an output backed up, before it is
/// called out. A deadlocked fabric only ever reports "did not complete within
/// N cycles", and a stalled run never writes report.json, so the one fact that
/// localises the deadlock -- which lane stopped moving -- was not recorded
/// anywhere. Comfortably longer than any legitimate miss or credit refill, so
/// a healthy run stays silent.
const STALL_REPORT_CYCLES: u64 = 2000;

/// Append one stall line to run_dir/stalls.log. Diagnostics must never be the
/// reason a run fails, so an I/O error here is dropped rather than propagated.
fn note_stall(run_dir: &Path, line: &str) {
    use std::io::Write;
    if let Ok(mut file) = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(run_dir.join("stalls.log"))
    {
        let _ = writeln!(file, "{line}");
    }
}

fn check_log(path: &Path) -> Result<()> {
    let file = fs::File::open(path)?;
    use std::io::{BufRead, BufReader};
    for line in BufReader::new(file).lines() {
        let line = line?;
        ensure!(
            !(line.contains("ERROR:")
                || line.contains("FAIL:")
                || line.contains("FATAL")
                || line.trim_start().starts_with("Error:")),
            "hardware failure in {}: {line}",
            path.display()
        );
    }
    Ok(())
}

pub fn run(path: &Path) -> Result<()> {
    let config: Config =
        serde_json::from_slice(&fs::read(path)?).context("fabric configuration")?;
    let planned = !config.nodes.is_empty();
    let composed = config.composition.is_some();
    let partitioned_chiplets = !composed
        && planned
        && config.design_mode.as_deref() == Some("chiplet")
        && config.nodes.iter().any(|n| n.chiplet.is_some());
    ensure!(!composed || planned, "composition requires explicit model instances");
    if let Some(c) = &config.composition {
        ensure!(c.chiplets == config.grid_x * config.grid_y, "logical chiplet grid mismatch");
        ensure!(c.members.len() == config.nodes.len(), "composition member count mismatch");
    }
    ensure!(
        !planned || matches!(config.design_mode.as_deref(), Some("non-chiplet" | "chiplet")),
        "design-driven plan requires an explicit non-chiplet or chiplet design_mode"
    );
    ensure!(
        planned || config.model.is_some(),
        "configuration needs either a design-derived node plan or a model"
    );
    // The mesh accounts for every node but one possible exception: the cache
    // backend's shared L2 lives in a node of its own, appended after the fabric
    // nodes so their indices -- which the program's absolute coordinates depend
    // on -- are unchanged. It is required to be last and to declare itself, so
    // a genuinely miscounted plan is still rejected.
    let mesh_nodes = config.grid_x * config.grid_y;
    let has_l2 = !composed && planned
        && config.nodes.len() == mesh_nodes + 1
        && config.nodes[mesh_nodes].class.as_deref() == Some("l2");
    let upper_nodes = if partitioned_chiplets && config.nodes.len() > mesh_nodes
        && config.nodes[mesh_nodes..].iter().all(|n| n.class.as_deref() == Some("upper"))
    {
        config.nodes.len() - mesh_nodes
    } else {
        0
    };
    ensure!(
        !planned || composed || config.nodes.len() == mesh_nodes || has_l2 || upper_nodes > 0,
        "node plan has {} entries but the mesh is {}x{} (plus at most one trailing L2 node or upper COMM nodes)",
        config.nodes.len(),
        config.grid_x,
        config.grid_y
    );
    // One geometry per node: a design's nodes differ in size, and only the
    // facing edges of neighbours have to agree.
    let mut geometries: Vec<Geometry> = if planned {
        config
            .nodes
            .iter()
            .map(|n| Geometry::of(n.width, n.height))
            .collect::<Result<_>>()?
    } else {
        let uniform = Geometry::new(config.grid_n, config.grid_x, config.grid_y)?;
        vec![uniform; config.grid_x * config.grid_y]
    };
    ensure!(config.period > 0, "bandwidth period must be positive");
    ensure!((1..=128).contains(&config.fifo_latency_cycles), "FIFO latency must be 1..=128 hardware cycles");
    ensure!(
        (1..=4096).contains(&config.epoch_cycles),
        "epoch_cycles must be 1..4096"
    );
    ensure!(
        config.quiet_cycles > 0 && config.quiet_cycles <= config.max_cycles,
        "invalid quiet_cycles"
    );
    let model_paths: Vec<&Path> = if planned {
        config.nodes.iter().map(|n| n.model.as_path()).collect()
    } else {
        vec![config.model.as_deref().unwrap()]
    };
    for p in model_paths
        .iter()
        .copied()
        .chain([&config.instructions, &config.data_dir, &config.run_dir].map(|p| p.as_path()))
    {
        ensure!(
            p.is_absolute(),
            "fabric paths must be absolute: {}",
            p.display()
        );
    }
    ensure!(
        model_paths.iter().all(|p| p.is_file()) && config.data_dir.is_dir(),
        "model or data directory missing"
    );
    // Every node's model is checked against the geometry that node is supposed
    // to have. Reusing one class's model at another class's position would put
    // the wrong units at the wrong coordinates without any runtime complaint.
    let mut model: Option<Model> = None;
    let mut node_models = Vec::new();
    for (index, path) in model_paths.iter().enumerate() {
        let candidate: Model =
            serde_json::from_slice(&fs::read(path.parent().unwrap().join("model.json"))?)?;
        ensure!(
            !(candidate.protocol_version == 4 && (candidate.control_bits != 0 || candidate.transport_mode != 0)),
            "pre-merge typed-v4 model is ambiguous; rebuild it with protocol6"
        );
        let expected = geometries[if planned { index } else { 0 }];
        ensure!(!composed || candidate.composition_abi == Some(1),
            "model lacks composed-node ABI; rebuilding its adapters is required");
        // Spill lanes join the slices of one chip (or one partitioned chiplet);
        // an unpartitioned chiplet or uniform node has no spill lanes.
        ensure!(
            candidate.spill_width == 0
                || (planned && candidate.protocol_version >= 7
                    && (composed || config.design_mode.as_deref() == Some("non-chiplet") || partitioned_chiplets)),
            "spill lanes need a protocol7 model in a one-chip or partitioned-chiplet design: {}",
            path.display()
        );
        let geometry = Geometry::of_mode(expected.width, expected.height, candidate.transport_mode)?
            .with_spill_planes(candidate.spill_width, candidate.spill_height,
                if candidate.protocol_version >= 9 { 7 } else { 6 })?;
        // Lanes past the spill planes carry cache traffic (pairs), an optional
        // 5-lane gateway port (partitioned hierarchical chiplets), and/or a
        // single wide-credit lane when a node has >8 external off-chip clients.
        let reported_lanes = candidate.lanes as usize;
        let is_upper = candidate.composed_service.as_deref() == Some("upper");
        let credit_extra = usize::from(candidate.credit_lane.is_some());
        let extra = reported_lanes.saturating_sub(geometry.lanes + credit_extra);
        let valid_extra = composed || is_upper || extra % (CACHE_SEAM_LANES as usize) == 0
            || (partitioned_chiplets && extra >= 5 && (extra - 5) % (CACHE_SEAM_LANES as usize) == 0);
        ensure!(
            reported_lanes >= geometry.lanes + credit_extra && valid_extra,
            "model reports {} lanes, not {} plus whole seam pairs: {}",
            candidate.lanes,
            geometry.lanes,
            path.display()
        );
        let geometry = geometry.with_cache(reported_lanes - geometry.lanes)?;
        if planned { geometries[index] = geometry; } else { geometries.fill(geometry); }
        ensure!(
            matches!(candidate.protocol_version, 3..=9)
                && (candidate.protocol_version >= 5 || candidate.transport_mode == 0)
                && (planned || candidate.grid_n == Some(config.grid_n))
                && (candidate.width, candidate.height) == (geometry.width, geometry.height),
            "model geometry/protocol does not match requested fabric: {}",
            path.display()
        );
        if candidate.protocol_version >= 5 {
            ensure!((candidate.grid_x, candidate.grid_y) == (config.grid_x, config.grid_y),
                "compiled model topology differs from requested fabric");
        }
        // A pre-v6 model cannot report off-chip credit wants, so the chip-wide
        // pool would see no demand and grant nothing -- silently strangling
        // off-chip traffic instead of failing (GH #49).
        ensure!(
            candidate.protocol_version >= 6
                || (config.design_mode.as_deref() != Some("non-chiplet") && !partitioned_chiplets),
            "a one-chip or partitioned-chiplet design needs a protocol6 model for chip-wide off-chip credit: {}",
            path.display()
        );
        if planned {
            if let Some(expected) = config.nodes[index].class.as_deref() {
                ensure!(
                    candidate.node_class.as_deref() == Some(expected),
                    "node {index} expects class {expected} but its model reports {:?}",
                    candidate.node_class
                );
            }
        }
        if let Some(first) = &model {
            ensure!(
                (first.data_words, first.config_words, first.protocol_version, first.transport_mode,
                 first.data_bits, first.control_bits, first.data_vcs, first.data_depth,
                 first.control_depth, first.skid_slots, first.grid_x, first.grid_y)
                    == (candidate.data_words, candidate.config_words, candidate.protocol_version, candidate.transport_mode,
                        candidate.data_bits, candidate.control_bits, candidate.data_vcs, candidate.data_depth,
                        candidate.control_depth, candidate.skid_slots, candidate.grid_x, candidate.grid_y),
                "node models disagree about the protocol ABI widths"
            );
        }
        node_models.push(candidate.clone());
        model = Some(candidate);
    }
    let model = model.unwrap();
    if !planned { node_models.resize(config.grid_x * config.grid_y, model.clone()); }
    let hybrid = model.transport_mode == 1;
    // Forward slots alone cannot hide a delayed hop-credit round trip.
    // The compiled boundary descriptor advertises actual additional storage.
    if hybrid && config.fifo_latency_cycles > 1 {
        ensure!(model.data_vcs > 0 && model.skid_slots / model.data_vcs >= model.data_depth + 2 * config.fifo_latency_cycles,
            "FIFO latency {} requires a pipelined boundary model with at least {} extra slots per VC; rebuild with --boundary-pipeline-latency {}",
            config.fifo_latency_cycles, 2 * config.fifo_latency_cycles, config.fifo_latency_cycles);
    }
    let clock_scale = if hybrid { 2 } else { 1 };
    let channel_depth = if hybrid { config.fifo_latency_cycles as usize } else { 20 };
    let feedback_channel_depth = if hybrid { config.fifo_latency_cycles as usize } else { 20 };
    ensure!(
        (1..=4096).contains(&model.data_words) && (1..=4096).contains(&model.config_words),
        "invalid model ABI widths"
    );
    let configs = instructions(&config.instructions, model.config_words)?;
    let config_count = configs.len();
    ensure!(
        fs::read(&config.instructions)? == fs::read(config.data_dir.join("instructions.hex"))?,
        "data_dir/instructions.hex differs from configured instruction file"
    );
    let count = if composed { config.nodes.len() } else { config.grid_x * config.grid_y };
    // `count` is the MESH, which is what link generation and geometry are
    // about. Per-node structures have to span every spawned worker, and on the
    // cache backend that includes the shared L2 sitting just past the mesh.
    let node_total = if has_l2 { count + 1 } else if upper_nodes > 0 { count + upper_nodes } else { count };
    // One chip means one off-chip interface. Separate chiplets legitimately
    // have one pool each, so they keep the in-node arbiter (GH #49).
    // Each logical chiplet gets ONE pool, independent of partition count.
    // The local index is deliberately dense within that pool, not the global
    // worker number. All pools participate in abort propagation.
    let credit_groups: Vec<Vec<usize>> = if let Some(c) = &config.composition {
        (0..c.chiplets).map(|chiplet| c.members.iter().enumerate()
            .filter_map(|(i,m)| (m.chiplet==chiplet && m.credit_client).then_some(i)).collect()).collect()
    } else if config.design_mode.as_deref()==Some("non-chiplet") {
        vec![(0..node_total).collect()]
    } else if partitioned_chiplets {
        let mut by_chip: std::collections::BTreeMap<usize, Vec<usize>> = std::collections::BTreeMap::new();
        for (i, n) in config.nodes.iter().take(count).enumerate() {
            let cid = n.chiplet.ok_or_else(|| anyhow::anyhow!("node {i} missing chiplet id in partitioned chiplet plan"))?;
            by_chip.entry(cid).or_default().push(i);
        }
        by_chip.into_values().collect()
    } else { vec![] };
    let mut pool_assignment=vec![None;node_total];
    let mut offchip_pools=Vec::new();
    for members in &credit_groups {
        ensure!(!members.is_empty(), "empty chiplet credit domain");
        let pi=offchip_pools.len();
        offchip_pools.push(Arc::new(OffChipPool::new(members.len(),config.offchip_read_refill,
            config.offchip_write_refill,config.offchip_read_refill.max(1),
            config.offchip_write_refill.max(1),config.offchip_refill_period)));
        for (local,&worker) in members.iter().enumerate() {pool_assignment[worker]=Some((pi,local));}
    }
    // Partition instructions per owning chiplet/node so all nodes program in parallel
    // (1 instruction per node per cycle) instead of broadcasting all configs serially.
    let mut per_node_configs: Vec<Vec<Vec<u32>>> = vec![Vec::new(); node_total];
    let parallel_program = !composed && !has_l2;
    let node_boxes: Vec<(usize, usize, usize, usize)> = (0..count)
        .map(|index| {
            let g = geometries[index];
            let (nx, ny) = if planned {
                (config.nodes[index].x, config.nodes[index].y)
            } else {
                ((index % config.grid_x) * g.width, (index / config.grid_x) * g.height)
            };
            (nx, ny, g.width, g.height)
        })
        .collect();
    for words in &configs {
        let mut target: Option<usize> = None;
        if parallel_program && !words.is_empty() {
            let low = words[0];
            let valid = ((low >> 21) & 1) != 0;
            if valid {
                let cx = ((low >> 14) & 0x7f) as usize;
                let cy = ((low >> 7) & 0x7f) as usize;
                for (idx, &(nx, ny, nw, nh)) in node_boxes.iter().enumerate() {
                    if cx >= nx && cx < nx + nw && cy >= ny && cy < ny + nh {
                        target = Some(idx);
                        break;
                    }
                }
            }
        }
        if let Some(idx) = target {
            per_node_configs[idx].push(words.clone());
        } else {
            for slot in &mut per_node_configs {
                slot.push(words.clone());
            }
        }
    }
    let max_per_node_configs = per_node_configs.iter().map(|v| v.len()).max().unwrap_or(0);
    let bandwidth_start = 8 * count as u64;
    let start_cycle = (9 + max_per_node_configs as u64)
        .max(bandwidth_start + 1)
        .max(config.min_start_cycle);
    ensure!(
        config.max_cycles < u64::MAX / clock_scale - config.epoch_cycles
            && config.max_cycles > start_cycle
            && config.quiet_cycles < config.max_cycles - start_cycle,
        "max_cycles too short for startup and completion, or too large"
    );
    fs::create_dir_all(&config.run_dir)?;
    // A failed repeat must not leave old success evidence in a reused directory.
    for name in ["completion.log", "report.json", "stalls.log"] {
        let old = config.run_dir.join(name);
        if old.exists() {
            fs::remove_file(old)?;
        }
    }
    // Preserve existing file-output locations for ROM-sized workloads. Large
    // streamed workloads retain their new output files in the run's data view.
    let worker_data = if configs.len() >= FILE_DECODER_CAPACITY {
        streamed_worker_data(&config.data_dir, &config.run_dir)?
    } else {
        config.data_dir.clone()
    };
    // A planned mesh carries its own link table, derived from the design's
    // partition; the uniform GRID_N path still computes one here.
    let mesh: Vec<(usize, usize, usize, usize)> = if planned {
        let mut sources = std::collections::HashSet::new();
        let mut destinations = std::collections::HashSet::new();
        // The L2 or upper COMM nodes sit just past the mesh, so links reaching
        // them are in range even though their indices are not mesh positions.
        let node_limit = node_total;
        for &(a, ap, b, bp) in &config.links {
            ensure!(
                a < node_limit
                    && b < node_limit
                    && ap < geometries[a].lanes
                    && bp < geometries[b].lanes,
                "link ({a},{ap}) -> ({b},{bp}) is outside the planned mesh"
            );
            // Cache seams share their own plane on both ends; partitioned
            // hierarchical gateway links pair extra gateway lanes on the fabric
            // node with lanes 20..25 on the chiplet's DamUpperNode.
            ensure!(composed || partitioned_chiplets || geometries[a].plane(ap) == geometries[b].plane(bp),
                "planned link crosses transport planes");
            ensure!(sources.insert((a, ap)) && destinations.insert((b, bp)),
                "duplicate planned link endpoint");
        }
        config.links.clone()
    } else {
        links(geometries[0], config.grid_x, config.grid_y)
    };
    let lane_plan = if let Some(c) = config.composition.as_ref() {
        Some(c.validate(
            &geometries.iter().map(|g| g.lanes).collect::<Vec<_>>(),
            &geometries.iter().map(|g| g.transport_lanes()).collect::<Vec<_>>(),
            &mesh,
        )?)
    } else if partitioned_chiplets {
        let mut outputs: Vec<Vec<Option<crate::composition::LanePolicy>>> =
            geometries.iter().map(|g| vec![None; g.lanes]).collect();
        let mut inputs = outputs.clone();
        for &(a, ap, b, bp) in &mesh {
            let same_chiplet = config.nodes.get(a).and_then(|n| n.chiplet)
                == config.nodes.get(b).and_then(|n| n.chiplet);
            let a_upper = config.nodes.get(a).and_then(|n| n.class.as_deref()) == Some("upper");
            let b_upper = config.nodes.get(b).and_then(|n| n.class.as_deref()) == Some("upper");
            let is_gateway = a_upper != b_upper;
            let is_spill = !a_upper && !b_upper && geometries[a].is_spill(ap);
            let is_cache = !is_gateway && !a_upper && !b_upper && geometries[a].is_cache(ap);
            let latency = if same_chiplet || is_spill || is_cache { 1 } else { config.fifo_latency_cycles };
            let throttled = !same_chiplet && !is_spill && !is_cache;
            let credit_backed = hybrid && !is_spill && !is_cache;
            let host_channel_depth = if is_gateway || (a_upper && b_upper) {
                latency as usize
            } else {
                geometries[a].host_channel_depth(ap, latency)
            };
            let policy = crate::composition::LanePolicy { latency, throttled, credit_backed, host_channel_depth };
            outputs[a][ap] = Some(policy);
            inputs[b][bp] = Some(policy);
        }
        Some(crate::composition::Checked { outputs, inputs, credit_groups: credit_groups.clone() })
    } else {
        None
    };
    if let Some(p) = &lane_plan {
        ensure!(p.credit_groups == credit_groups, "credit ownership changed during validation");
    }
    let epochs = Arc::new(Epochs::new(
        node_total,
        start_cycle,
        config.max_cycles,
        config.quiet_cycles,
    ));
    let summaries = Arc::new(Mutex::new(Vec::new()));
    let mut program = ProgramBuilder::default();
    let mut inputs: Vec<Vec<Option<Receiver<Flit>>>> = (0..node_total)
        .map(|i| (0..geometries[i].lanes).map(|_| None).collect())
        .collect();
    let mut outputs: Vec<Vec<Option<Sender<Flit>>>> = (0..node_total)
        .map(|i| (0..geometries[i].lanes).map(|_| None).collect())
        .collect();
    for &(a, ap, b, bp) in &mesh {
        let latency = lane_plan.as_ref().and_then(|p|p.outputs[a][ap]).map_or(config.fifo_latency_cycles,|p|p.latency);
        let depth = lane_plan.as_ref().and_then(|p| p.outputs[a][ap])
            .map_or_else(|| geometries[a].host_channel_depth(ap, latency), |p| p.host_channel_depth);
        let (tx, rx) = program.bounded::<Flit>(depth);
        outputs[a][ap] = Some(tx);
        inputs[b][bp] = Some(rx);
    }
    let progress = std::env::var("DAM_PROGRESS").as_deref() == Ok("1");
    let mut writer = FunctionContext::new();
    let mut broadcasts = Vec::new();
    let mut initialized = Vec::new();
    for (index, (input, output)) in inputs.into_iter().zip(outputs).enumerate() {
        let mut context = FunctionContext::new();
        let (tx, control) = program.unbounded::<Control>();
        tx.attach_sender(&writer);
        control.attach_receiver(&context);
        broadcasts.push(tx);
        let (ack, ready) = program.unbounded::<bool>();
        ack.attach_sender(&context);
        ready.attach_receiver(&writer);
        initialized.push(ready);
        for rx in input.iter().flatten() {
            rx.attach_receiver(&context);
        }
        for tx in output.iter().flatten() {
            tx.attach_sender(&context);
        }
        let cfg = config.clone();
        let worker_data = worker_data.clone();
        let pool = pool_assignment[index].map(|(p,local)|(offchip_pools[p].clone(),local));
        let all_pools=offchip_pools.clone();
        let input_policy=lane_plan.as_ref().map(|p|p.inputs[index].clone());
        let output_policy=lane_plan.as_ref().map(|p|p.outputs[index].clone());
        let geometry = geometries[index];
        let model_path = if planned {
            config.nodes[index].model.clone()
        } else {
            config.model.clone().unwrap()
        };
        // Absolute placement: a design gives it per node, because ragged tiles
        // make it something other than index * uniform width.
        let (x, y) = if planned {
            (config.nodes[index].x, config.nodes[index].y)
        } else {
            (
                (index % config.grid_x) * geometry.width,
                (index / config.grid_x) * geometry.height,
            )
        };
        let group = epochs.clone();
        let reports = summaries.clone();
        let instruction_count = per_node_configs[index].len();
        let data_words = model.data_words;
        let config_words = model.config_words;
        let expected_model = node_models[index].clone();
        context.set_run(move |time| {
            checked_context(time, &group, &format!("chiplet {index}"), |time| {
                let log = cfg.run_dir.join(format!("chip_{index}.log"));
                // Install before spawn/ABI checks: any early failure must release all domains.
                let _pool_guard = PoolGuard(all_pools);
                let mut worker = NodeWorker::spawn_composed(&model_path, &worker_data, &log,cfg.composition.is_some())?;
                ensure!(
                    (
                        worker.hello.lanes as usize,
                        worker.hello.width as usize,
                        worker.hello.height as usize,
                        worker.hello.data_words as usize,
                        worker.hello.config_words as usize
                    ) == (
                        geometry.lanes,
                        geometry.width,
                        geometry.height,
                        data_words,
                        config_words
                    ),
                    "worker hello differs from model ABI"
                );
                let hello = &worker.hello;
                ensure!(hello.protocol_version == expected_model.protocol_version &&
                        hello.transport_mode == expected_model.transport_mode &&
                        (hello.spill_width as usize, hello.spill_height as usize)
                            == (expected_model.spill_width, expected_model.spill_height),
                        "worker transport/protocol differs from model ABI");
                if expected_model.protocol_version == 5 {
                    ensure!((hello.data_bits, hello.control_bits, hello.data_vcs, hello.data_depth,
                             hello.control_depth, hello.skid_slots, hello.grid_x as usize, hello.grid_y as usize)
                        == (expected_model.data_bits, expected_model.control_bits, expected_model.data_vcs,
                            expected_model.data_depth, expected_model.control_depth, expected_model.skid_slots,
                            expected_model.grid_x, expected_model.grid_y),
                        "worker transport descriptor differs from model ABI");
                }
                let mut report = NodeReport {
                    index,
                    pid: worker.pid(),
                    x_offset: x,
                    y_offset: y,
                    configs_written: 0,
                    start_cycle: 0,
                    simulated_cycles: 0,
                    location_acknowledged: false,
                    status: Vec::new(),
                    last_status: 0,
                    sent: 0,
                    received: 0,
                    spill_sent: 0,
                    cache_sent: 0,
                    full_port_cycles: 0,
                    pending_polls: 0,
                };
                // One egress and one ingress state per incoming physical side.
                // Uniform settings today; keeping both preserves independent-budget semantics.
                let mut budgets: Vec<_> = (0..4)
                    .map(|_| {
                        (
                            Budget::new(geometry.side_ports(), cfg.credits, cfg.period, cfg.bypass),
                            Budget::new(geometry.side_ports(), cfg.credits, cfg.period, cfg.bypass),
                        )
                    })
                    .collect();
                let credit_backed = |lane:usize| input_policy.as_ref().and_then(|p|p[lane])
                    .map_or(hybrid && !geometry.is_spill(lane), |p|p.credit_backed);
                let throttled = |lane:usize| input_policy.as_ref().and_then(|p|p[lane]).map_or(true,|p|p.throttled);
                // Grants for cycle t are arbitrated from the wants every node
                // reported for t-1, which sits inside the latency the in-node
                // hub already had (it sampled wants and published grants
                // through ConfigRegs).
                let mut offchip_grants = 0u32;
                let mut wide_grants=[0u32;16];
                let phase_clients = expected_model.phased_read_clients;
                let mut phases = vec![255u8; phase_clients.unwrap_or(0)];
                let credit_lane=expected_model.credit_lane;
                ensure!(phase_clients.is_some() == (cfg.read_phase_priority && credit_lane.is_some()),
                    "the selected model and requested phase arbitration mode differ");
                let decodes_program = credit_lane.is_some() || expected_model.composed_service.as_deref() == Some("upper");
                ensure!(expected_model.phased_program == (cfg.read_phase_priority && decodes_program),
                    "fabric model was built for a different instruction format");
                if let Some(n) = phase_clients {
                    ensure!(n <= expected_model.credit_clients && data_words >= 17 + n.div_ceil(4),
                        "phase-tagged credit packet exceeds declared model width");
                }
                if let Some(lane)=credit_lane {
                    ensure!(lane>=geometry.transport_lanes() && lane<geometry.lanes && data_words>=16,
                        "invalid wide-credit lane descriptor");
                    ensure!(pool.is_some() && expected_model.credit_clients>0 && expected_model.credit_clients<=256,
                        "wide-credit model lacks a valid chiplet pool/client count");
                    ensure!(input[lane].is_none() && output[lane].is_none(), "wide-credit lane aliases a physical link");
                }
                // Per-lane stall counters. `refused` counts cycles where the
                // transport presented a flit and the hardware would not take
                // it; `backed_up` counts cycles where the hardware had an
                // output channel with no room. Between them they say which
                // half of a seam or mesh link stopped moving, which is the
                // one thing the timeout message cannot say.
                let mut refused = vec![0u64; geometry.lanes];
                let mut backed_up = vec![0u64; geometry.lanes];
                let progress_clock = Instant::now();
                let mut begin = 0;
                loop {
                    let end = (begin + cfg.epoch_cycles).min(cfg.max_cycles);
                    let mut history = Vec::with_capacity((end - begin) as usize);
                    for cycle in begin..end {
                        group.check()?;
                        let reply = if cycle == 0 {
                            let (corner_x, corner_y) =
                                if let Some(origin)=cfg.nodes.get(index).and_then(|n|n.chiplet_origin) {
                                    (origin[0],origin[1])
                                } else if cfg.design_mode.as_deref() == Some("non-chiplet") {
                                    (0, 0)
                                } else {
                                    (x as u32, y as u32)
                                };
                            let spill = if planned {
                                let node = &cfg.nodes[index];
                                [node.spill_origin[0], node.spill_origin[1], node.spill_peers]
                            } else {
                                [0, 0, 0]
                            };
                            let reply =
                                worker.set_placement(x as u32, y as u32, corner_x, corner_y, spill)?;
                            ensure!(reply.status & 32 != 0, "hardware location not accepted");
                            ack.enqueue(time, ChannelElement::new(Time::new(clock_scale), true))?;
                            report.location_acknowledged = true;
                            if progress {
                                eprintln!("DAM_LOCATION node={index} x={x} y={y}");
                            }
                            reply
                        } else {
                            let command = match control.peek() {
                                PeekResult::Something(element) if element.time <= time.tick() => {
                                    ensure!(
                                        element.time.time() == cycle * clock_scale,
                                        "late configuration message"
                                    );
                                    Some(control.dequeue(time)?.data)
                                }
                                _ => None,
                            };
                            let mut pending = Vec::new();
                            let mut wants = vec![vec![false; geometry.side_ports()]; 4];
                            for (lane, rx) in input.iter().enumerate() {
                                if let Some(rx) = rx {
                                    if let PeekResult::Something(element) = rx.peek() {
                                        if element.time <= time.tick() {
                                            if lane < geometry.data_lanes() && throttled(lane) {
                                                let (side, port) = geometry.side_port(lane);
                                                wants[side][port] = true;
                                            }
                                            pending.push((lane as u32, element.data.0));
                                        }
                                    }
                                }
                            }
                            let mut incoming: Vec<_> = pending
                                .into_iter()
                                .filter(|(lane, _)| {
                                    if *lane as usize >= geometry.data_lanes() || !throttled(*lane as usize) {
                                        return true;
                                    }
                                    let (side, port) = geometry.side_port(*lane as usize);
                                    cycle >= bandwidth_start
                                        && budgets[side].0.available(port)
                                        && budgets[side].1.available(port)
                                })
                                .collect();
                            // Guaranteed credit-backed inputs are removed before output
                            // capacity queries. No hardware clock occurs between pop and
                            // step; missing ACK is fatal, never a silently lost flit.
                            // Spill lanes are not credit-backed: they stay queued until
                            // the node acknowledges them, as legacy lanes do.
                            if hybrid {
                                for (lane, _) in &incoming {
                                    if credit_backed(*lane as usize) {
                                        input[*lane as usize].as_ref().unwrap().dequeue(time)?;
                                    }
                                }
                                time.advance(Time::new(cycle * clock_scale + 1));
                            }
                            let mut ready = vec![false; geometry.lanes];
                            for (lane, tx) in output.iter().enumerate() {
                                if let Some(tx) = tx {
                                    ready[lane] =
                                        available(tx, time, &group, &mut report.pending_polls)?;
                                    if !ready[lane] {
                                        report.full_port_cycles += 1;
                                        backed_up[lane] += 1;
                                        if backed_up[lane] == STALL_REPORT_CYCLES {
                                            note_stall(&cfg.run_dir, &format!(
                                                "node {index} lane {lane} output full for {STALL_REPORT_CYCLES} cycles, through cycle {cycle}"));
                                        }
                                    } else {
                                        backed_up[lane] = 0;
                                    }
                                }
                            }
                            let opcode = command.as_ref().map(|c| c.opcode).unwrap_or(0);
                            let words =
                                command.as_ref().map(|c| c.config.as_slice()).unwrap_or(&[]);
                            ensure!(
                                opcode == 0 || incoming.is_empty(),
                                "traffic during global configuration"
                            );
                            if let Some(lane)=credit_lane {
                                let mut bits=vec![0;data_words as usize];bits[..16].copy_from_slice(&wide_grants);
                                if let Some(n) = phase_clients {
                                    bits[16] = 0x52500000 | n as u32;
                                    for (client, phase) in phases.iter().enumerate() {
                                        bits[17 + client / 4] |= u32::from(*phase) << (8 * (client % 4));
                                    }
                                }
                                if opcode==0 { incoming.push((lane as u32,bits)); }
                                ready[lane]=true;
                            }
                            let reply =
                                worker.step(opcode, words, &incoming, &ready, offchip_grants)?;
                            ensure!(reply.status & 1 != 0, "hardware location uninitialized");
                            ensure!(
                                reply.received.len() == geometry.lanes,
                                "invalid receive mask width"
                            );
                            if opcode == 1 {
                                ensure!(reply.status & 8 != 0, "configuration not accepted");
                                report.configs_written += 1;
                            }
                            if opcode == 2 {
                                ensure!(
                                    reply.status & 16 != 0 && cycle == start_cycle,
                                    "start not accepted at expected cycle"
                                );
                                report.start_cycle = cycle;
                            }
                            let mut used = vec![vec![false; geometry.side_ports()]; 4];
                            for (lane, _) in &incoming {
                                if credit_lane==Some(*lane as usize) {
                                    ensure!(reply.received[*lane as usize], "wide-credit grant not acknowledged");
                                    continue;
                                }
                                let prepopped = credit_backed(*lane as usize);
                                ensure!(!prepopped || reply.received[*lane as usize],
                                        "credit-backed hybrid input was not acknowledged");
                                let lane_ix = *lane as usize;
                                if reply.received[lane_ix] {
                                    refused[lane_ix] = 0;
                                    if !prepopped {
                                        input[lane_ix].as_ref().unwrap().dequeue(time)?;
                                    }
                                    report.received += 1;
                                    if lane_ix < geometry.data_lanes() && throttled(lane_ix) {
                                        let (side, port) = geometry.side_port(lane_ix);
                                        used[side][port] = true;
                                    }
                                } else {
                                    refused[lane_ix] += 1;
                                    if refused[lane_ix] == STALL_REPORT_CYCLES {
                                        note_stall(&cfg.run_dir, &format!(
                                            "node {index} refused a delivered flit on lane {lane_ix} for {STALL_REPORT_CYCLES} cycles, through cycle {cycle}"));
                                    }
                                }
                            }
                            if cycle >= bandwidth_start {
                                for side in 0..4 {
                                    budgets[side].0.advance(&wants[side], &used[side]);
                                    budgets[side].1.advance(&wants[side], &used[side]);
                                }
                            }
                            for (lane, words) in &reply.outputs {
                                let lane = *lane as usize;
                                if credit_lane==Some(lane) { continue; }
                                ensure!(
                                    lane < ready.len() && ready[lane],
                                    "unready hardware output"
                                );
                                output[lane].as_ref().unwrap().enqueue(
                                    time,
                                    ChannelElement::new(Time::new((cycle+u64::from(output_policy.as_ref().and_then(|p|p[lane]).map_or(cfg.fifo_latency_cycles,|p|p.latency)))*clock_scale), Flit(words.clone())),
                                )?;
                                report.sent += 1;
                                if geometry.is_cache(lane) {
                                    report.cache_sent += 1;
                                } else if lane >= geometry.transport_lanes() {
                                    report.spill_sent += 1;
                                }
                            }
                            reply
                        };
                        ensure!(
                            reply.cycle == cycle && time.tick().time() == cycle*clock_scale + if hybrid && cycle != 0 {1} else {0},
                            "hardware/DAM clock drift"
                        );
                        if cycle < 2 {
                            report.status.push(reply.status);
                        }
                        report.last_status = reply.status;
                        history.push(Activity {
                            finished_idle: reply.status & 2 != 0 && reply.status & 4 == 0,
                            sent: reply.outputs.iter().filter(|(lane,_)|credit_lane!=Some(*lane as usize)).count() as u64,
                            received: reply.received.iter().enumerate().filter(|(lane,v)|**v && credit_lane!=Some(*lane)).count() as u64,
                        });
                        // Publish this cycle BEFORE blocking at the rendezvous.
                        // A peer waiting on a channel from this node needs our
                        // time to advance to know nothing more is coming at the
                        // old tick; blocking first deadlocks the pair, the same
                        // rule Epochs::arrive documents for epoch boundaries.
                        time.advance(Time::new((cycle+1)*clock_scale));
                        // Every node meets here each cycle so one shared bucket
                        // can be arbitrated chip-wide; nodes otherwise run a
                        // whole epoch independently.
                        if let Some(lane)=credit_lane {
                            let mut r=[0;8];let mut w=[0;8];
                            if cycle>0 {
                                let bits=&reply.outputs.iter().find(|(l,_)|*l as usize==lane)
                                    .ok_or_else(||anyhow::anyhow!("missing wide-credit wants"))?.1;
                                r.copy_from_slice(&bits[..8]);w.copy_from_slice(&bits[8..16]);
                                if let Some(n) = phase_clients {
                                    ensure!(bits.get(16) == Some(&(0x52500000 | n as u32)),
                                        "wrong phase header on wide-credit wants");
                                    for (client, phase) in phases.iter_mut().enumerate() {
                                        *phase = (bits[17 + client / 4] >> (8 * (client % 4))) as u8;
                                    }
                                }
                                for client in expected_model.credit_clients..256 {
                                    ensure!((r[client/32]|w[client/32]) & (1 << (client%32)) == 0,
                                        "wide-credit demand outside declared client count");
                                }
                            }
                            let (p,local)=pool.as_ref().unwrap();
                            wide_grants=p.exchange_ranked(*local,cycle,r,w,&phases);
                        } else {
                        offchip_grants = match &pool {
                            Some((p,local)) => p.exchange(
                                *local,
                                cycle,
                                reply.offchip_read_wants,
                                reply.offchip_write_wants,
                            ),
                            None => 0,
                        };
                        }
                    }
                    // Publishing E before the coordination wait is essential for causality.
                    ensure!(
                        time.tick().time() == end*clock_scale,
                        "epoch ended at wrong logical tick"
                    );
                    let completed = group.arrive(index, begin, history)?;
                    if progress && index == 0 {
                        eprintln!("DAM_PROGRESS cycle={end} start_cycle={start_cycle} execution_cycles={} configs_node0={} status_node0={:#x} completed={completed} wall_seconds={:.3}",
                            end.saturating_sub(start_cycle), report.configs_written,
                            report.last_status, progress_clock.elapsed().as_secs_f64());
                    }
                    if completed {
                        report.simulated_cycles = end;
                        break;
                    }
                    begin = end;
                }
                ensure!(
                    report.configs_written == instruction_count
                        && report.start_cycle == start_cycle,
                    "incomplete instruction/start broadcast"
                );
                worker.request_statistics()?;
                worker.finish()?;
                check_log(&log)?;
                reports
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .push(report);
                Ok(())
            });
        });
        program.add_child(context);
    }
    let writer_group = epochs.clone();
    writer.set_run(move |time| {
        checked_context(time, &writer_group, "configuration writer", |time| {
            for ready in initialized {
                ensure!(
                    ready.dequeue(time)?.data,
                    "location acknowledgment rejected"
                );
            }
            writer_group.check()?;
            time.advance(Time::new(8*clock_scale));
            for step in 0..max_per_node_configs {
                for (idx, tx) in broadcasts.iter().enumerate() {
                    if let Some(words) = per_node_configs[idx].get(step) {
                        tx.enqueue(
                            time,
                            ChannelElement::new(
                                time.tick() + clock_scale,
                                Control {
                                    opcode: 1,
                                    config: words.clone(),
                                },
                            ),
                        )?;
                    }
                }
                time.incr_cycles(clock_scale);
            }
            time.advance(Time::new((start_cycle - 1)*clock_scale));
            for tx in &broadcasts {
                tx.enqueue(
                    time,
                    ChannelElement::new(
                        time.tick() + clock_scale,
                        Control {
                            opcode: 2,
                            config: Vec::new(),
                        },
                    ),
                )?;
            }
            Ok(())
        });
    });
    program.add_child(writer);
    let start = Instant::now();
    let executed = program
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()?,
        )?
        .run(RunOptions::default());
    epochs.check()?;
    ensure!(executed.passed(), "DAM fabric execution failed");
    let (simulated_cycles, global_done_cycle) = epochs.completion()?;
    let mut nodes = summaries.lock().unwrap_or_else(|p| p.into_inner());
    nodes.sort_by_key(|n| n.index);
    ensure!(nodes.len() == node_total, "missing node completion reports");
    let nodes = std::mem::take(&mut *nodes);
    let (oc_reads,oc_writes,oc_cycles)=offchip_pools.iter().map(|p|p.totals())
        .fold((0,0,0),|(r,w,c),(rr,ww,cc)|(r+rr,w+ww,c.max(cc)));
    if composed {
        let pools:Vec<_>=offchip_pools.iter().enumerate().map(|(id,p)|{
            let (reads,writes,cycles)=p.totals();
            serde_json::json!({"chiplet":id,"members":credit_groups[id],"read_grants":reads,"write_grants":writes,"cycles":cycles})
        }).collect();
        let memory_transport: Vec<_> = config.composition.as_ref().unwrap().links.iter()
            .filter(|l| l.kind == crate::composition::LinkKind::Memory)
            .map(|l| serde_json::json!({"source":l.source,"source_lane":l.source_lane,
                "destination":l.destination,"destination_lane":l.destination_lane,
                "latency_cycles":l.latency_cycles,"transport_slots":l.kind.host_channel_depth(l.latency_cycles),
                "registered_ack_slots":1})).collect();
        fs::write(config.run_dir.join("composition-report.json"),serde_json::to_vec_pretty(
            &serde_json::json!({"composition":config.composition,"credit_pools":pools,
                "memory_transport":memory_transport}))?)?;
    }
    let report = Report { grid: (config.grid_x, config.grid_y), grid_n: config.grid_n,
        offchip_read_grants: oc_reads, offchip_write_grants: oc_writes,
        offchip_pool_cycles: oc_cycles,
        offchip_read_refill: if offchip_pools.is_empty(){0}else{config.offchip_read_refill},
        offchip_write_refill: if offchip_pools.is_empty(){0}else{config.offchip_write_refill},
        design: config.design.clone(), design_mode: config.design_mode.clone(),
        channel_depth, fifo_latency_cycles: config.fifo_latency_cycles, feedback_channel_depth, host_ticks_per_cycle: clock_scale, transport_mode: model.transport_mode,
        directed_channels: mesh.len(), instructions: config_count,
        simulated_cycles, global_done_cycle, execution_cycles: global_done_cycle - start_cycle, start_cycle,
        observed_quiet_cycles: simulated_cycles - global_done_cycle, wall_seconds: start.elapsed().as_secs_f64(),
        boundary_transfers: nodes.iter().map(|n| n.sent).sum(),
        spill_transfers: nodes.iter().map(|n| n.spill_sent).sum(), cache_transfers: nodes.iter().map(|n| n.cache_sent).sum(), credits: config.credits, period: config.period,
        bypass: config.bypass, nodes,
        completion_contract: "all hardware finished/idle, no boundary traffic or outstanding flits for a final quiet suffix" };
    fs::write(
        config.run_dir.join("report.json"),
        serde_json::to_string_pretty(&report)?,
    )?;
    let completion = format!(
        "CHIPLET_GLOBAL_DONE cycle={}\nCHIPLET_EXECUTION_CYCLES={}\nChiplet test complete\n",
        report.global_done_cycle, report.execution_cycles
    );
    fs::write(config.run_dir.join("completion.log"), &completion)?;
    print!("{completion}");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    /// Drive every node through one pool cycle and return each node's grants.
    #[test]
    fn wide_pool_serves_all_clients_without_multiplying_chiplet_bandwidth() {
        let pool=OffChipPool::new(4,1,1,1,1,1);
        let mut seen=[[false;256];4];
        let mut state=pool.state.lock().unwrap();
        for node in 0..4 {
            for client in 0..36 {state.read_wants[node][client/32]|=1<<(client%32);}
            state.write_wants[node][7]=1<<31; // exercise the final ABI bit
        }
        for cycle in 0..288 {
            state.cycle=cycle;pool.arbitrate(&mut state);
            let mut reads=0;let mut writes=0;
            for node in 0..4 {
                for client in 0..256 {
                    let r=(state.grants[node][client/32]>>(client%32))&1;
                    reads+=r;seen[node][client]|=r!=0;
                    writes+=(state.grants[node][8+client/32]>>(client%32))&1;
                }
            }
            assert_eq!((reads,writes),(1,1));
        }
        assert!(seen.iter().all(|node|node[..36].iter().all(|v|*v)));
        assert!(seen.iter().all(|node|node[36..].iter().all(|v|!*v)));
    }

    #[test]
    fn dropping_guard_aborts_every_chiplet_pool() {
        let pools=vec![Arc::new(OffChipPool::new(2,1,1,1,1,1)),Arc::new(OffChipPool::new(2,1,1,1,1,1))];
        drop(PoolGuard(pools.clone()));
        for p in pools {assert_eq!(p.exchange_wide(0,0,[u32::MAX;8],[u32::MAX;8]),[0;16]);}
    }

    #[test]
    fn earlier_read_wins_across_nodes_even_when_sites_change_phase() {
        let pool = OffChipPool::new(2, 1, 1, 1, 1, 1);
        std::thread::scope(|scope| {
            for node in 0..2 {
                let pool = &pool;
                scope.spawn(move || {
                    let mut wants = [0; 8];
                    let client = [5, 2][node];
                    wants[0] = 1 << client;
                    let mut tags = [255; 6];
                    for cycle in 0..22 {
                        let phases = match cycle {
                            0..=7 => [3, 6],
                            8..=15 => [6, 3],
                            _ => [3, 3],
                        };
                        tags[client] = phases[node];
                        let grant = pool.exchange_ranked(node, cycle, wants, wants, &tags);
                        let expected = match cycle {
                            0..=7 => 0,
                            8..=15 => 1,
                            _ => cycle as usize % 2,
                        };
                        assert_eq!(grant[0], if expected == node { wants[0] } else { 0 });
                        assert_eq!(grant[8], if (cycle as usize % 2) == node { wants[0] } else { 0 });
                    }
                });
            }
        });
        assert_eq!(pool.totals(), (22, 22, 22));
    }

    #[test]
    fn ranked_sparse_requests_respect_budget_and_serve_unranked_alone() {
        let pool = OffChipPool::new(1, 2, 1, 2, 1, 1);
        let mut wants = [0; 8];
        wants[0] = 3;
        wants[7] = 1 << 31;
        let grants = pool.exchange_ranked(0, 0, wants, [0; 8], &[8, 2]);
        assert_eq!(grants[0], 3);
        assert_eq!(grants[7], 0);
        wants[0] = 0;
        let grants = pool.exchange_ranked(0, 1, wants, [0; 8], &[8, 2]);
        assert_eq!(grants[7], 1 << 31);
        assert_eq!(pool.exchange_ranked(0, 2, [0; 8], [0; 8], &[]), [0; 16]);
        assert_eq!(pool.totals(), (3, 0, 3));
    }

    fn pool_cycle(pool: &Arc<OffChipPool>, cycle: u64, wants: &[(u8, u8)]) -> Vec<u32> {
        let handles: Vec<_> = wants
            .iter()
            .enumerate()
            .map(|(index, &(rd, wr))| {
                let pool = Arc::clone(pool);
                std::thread::spawn(move || pool.exchange(index, cycle, rd, wr))
            })
            .collect();
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    }

    #[test]
    fn pool_caps_aggregate_reads_across_nodes() {
        // The #49 bug: sixteen nodes each owning a bucket served sixteen reads
        // per cycle. One shared bucket must serve the chip's rate, no matter
        // how many nodes ask.
        let pool = Arc::new(OffChipPool::new(4, 2, 1, 2, 1, 1));
        let wants = vec![(0b11u8, 0b1u8); 4];
        for cycle in 0..8 {
            let grants = pool_cycle(&pool, cycle, &wants);
            let reads: u32 = grants.iter().map(|g| (g & 0xFF).count_ones()).sum();
            let writes: u32 = grants.iter().map(|g| (g >> 8 & 0xFF).count_ones()).sum();
            assert_eq!(reads, 2, "cycle {cycle}: eight clients asked, chip serves 2");
            assert_eq!(writes, 1, "cycle {cycle}: chip serves 1 write");
        }
        assert_eq!(pool.totals(), (16, 8, 8));
    }

    #[test]
    fn pool_period_expresses_sub_cycle_rates() {
        // refill 1 every 16 cycles = 0.0625 reads/cycle, the setting used to
        // show the cap binds on a workload that wants ~0.2/cycle.
        let pool = Arc::new(OffChipPool::new(2, 1, 1, 1, 1, 16));
        let wants = vec![(0xFFu8, 0u8); 2];
        let mut granted = 0u32;
        for cycle in 0..64 {
            let grants = pool_cycle(&pool, cycle, &wants);
            granted += grants.iter().map(|g| (g & 0xFF).count_ones()).sum::<u32>();
        }
        assert_eq!(granted, 4, "64 cycles at one credit per 16 is four reads");
    }

    #[test]
    fn pool_round_robin_does_not_starve_a_node() {
        // One credit per cycle and two permanently hungry nodes: each must get
        // half, or a node behind a greedy peer never reaches memory.
        let pool = Arc::new(OffChipPool::new(2, 1, 1, 1, 1, 1));
        let wants = vec![(0b1u8, 0u8); 2];
        let mut per_node = [0u32; 2];
        for cycle in 0..20 {
            for (node, grant) in pool_cycle(&pool, cycle, &wants).iter().enumerate() {
                per_node[node] += grant & 0xFF;
            }
        }
        assert_eq!(per_node, [10, 10]);
    }

    #[test]
    fn pool_write_only_clients_share_sparse_refills() {
        // No read grants may be needed to rotate write priority. Exercise
        // multiple clients in one node as well as a client in another node.
        let pool = Arc::new(OffChipPool::new(2, 0, 1, 0, 1, 4));
        let wants = [(0, 0b1000_0001), (0, 0b0000_1000)];
        let mut served = [0; 3];
        for cycle in 0..48 {
            let grants = pool_cycle(&pool, cycle, &wants);
            let writes: u32 = grants.iter().map(|g| (g >> 8 & 0xFF).count_ones()).sum();
            assert_eq!(writes, u32::from(cycle % 4 == 0));
            assert!(grants.iter().all(|g| g & 0xFF == 0));
            served[0] += (grants[0] >> 8) & 1;
            served[1] += (grants[0] >> 15) & 1;
            served[2] += (grants[1] >> 11) & 1;
        }
        assert_eq!(served, [4, 4, 4]);
        assert_eq!(pool.totals(), (0, 12, 48));
    }

    #[test]
    fn pool_read_traffic_cannot_pin_write_priority() {
        // Read winners visit client0 on each node. A shared cursor would
        // repeatedly start writes at client1 and starve both client0 writers.
        let pool = Arc::new(OffChipPool::new(2, 1, 1, 1, 1, 1));
        let wants = [(1, 3), (1, 3)];
        let mut reads = [0; 2];
        let mut writes = [0; 4];
        for cycle in 0..32 {
            let grants = pool_cycle(&pool, cycle, &wants);
            for (node, grant) in grants.into_iter().enumerate() {
                reads[node] += grant & 1;
                writes[node * 2] += (grant >> 8) & 1;
                writes[node * 2 + 1] += (grant >> 9) & 1;
            }
        }
        assert_eq!(reads, [16, 16]);
        assert_eq!(writes, [8, 8, 8, 8]);
        assert_eq!(pool.totals(), (32, 32, 32));
    }

    #[test]
    fn pool_abort_releases_waiters() {
        // A node that dies mid-cycle must not strand its peers in the condvar.
        let pool = Arc::new(OffChipPool::new(2, 2, 1, 2, 1, 1));
        let waiter = {
            let pool = Arc::clone(&pool);
            std::thread::spawn(move || pool.exchange(0, 0, 1, 0))
        };
        let (tx, rx) = mpsc::channel();
        let closer = {
            let pool = Arc::clone(&pool);
            std::thread::spawn(move || {
                std::thread::sleep(Duration::from_millis(50));
                pool.abort();
                tx.send(()).unwrap();
            })
        };
        rx.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!(waiter.join().unwrap(), 0, "aborted exchange grants nothing");
        closer.join().unwrap();
    }

    #[test]
    fn file_decoder_threshold_matches_hardware() {
        let hardware = include_str!("../../../../src/System/ModernHeteroSystem.bsv");
        assert!(hardware.contains(&format!("typedef {FILE_DECODER_CAPACITY} NUM_MAX_INSTRUCTIONS;")));
    }

    #[test]
    fn streamed_instructions_are_not_limited_by_file_decoder_rom() {
        let path = std::env::temp_dir().join(format!(
            "dam-streamed-instructions-{}.hex", std::process::id()
        ));
        for count in [0, 820, 1023, 1024, 5350] {
            fs::write(&path, format!("{count:08x}\n{}", "00000001\n".repeat(count))).unwrap();
            let parsed = instructions(&path, 1).expect("host-streamed program must load");
            assert_eq!(parsed.len(), count);
            assert!(parsed.iter().all(|words| words == &[1]));
        }
        for invalid in ["00000334\n00000001\n", "00000000\n00000001\n",
                        "100000000\n", "00000001\ngg\n", "00000001\n100000000\n"] {
            fs::write(&path, invalid).unwrap();
            assert!(instructions(&path, 1).is_err(), "malformed program must fail: {invalid}");
        }
        fs::remove_file(path).unwrap();
    }

    #[test]
    fn streamed_worker_view_isolates_unused_rom_and_preserves_assets() {
        let root = std::env::temp_dir().join(format!("dam-worker-view-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let data = root.join("data");
        let run = root.join("run");
        fs::create_dir(&data).unwrap();
        fs::create_dir(&run).unwrap();
        let original = "000014e6\nactual host program\n";
        fs::write(data.join("instructions.hex"), original).unwrap();
        fs::write(data.join("tensor.hex"), "1234\n").unwrap();
        fs::create_dir(data.join("nested")).unwrap();
        fs::write(data.join("nested/asset.hex"), "5678\n").unwrap();
        let view = streamed_worker_data(&data, &run).unwrap();
        assert_eq!(fs::read_to_string(view.join("instructions.hex")).unwrap(), "00000000\n");
        assert_eq!(fs::read_to_string(data.join("instructions.hex")).unwrap(), original);
        assert_eq!(fs::read_to_string(view.join("tensor.hex")).unwrap(), "1234\n");
        assert_eq!(fs::read_to_string(view.join("nested/asset.hex")).unwrap(), "5678\n");
        let second = streamed_worker_data(&data, &run).unwrap();
        assert_ne!(view, second, "repeated runs preserve prior data views");
        fs::remove_dir_all(root).unwrap();
    }

    fn exercise(epochs: Arc<Epochs>, histories: Vec<Vec<Vec<Activity>>>) -> Vec<Result<bool>> {
        let (tx, rx) = mpsc::channel();
        for (index, node_epochs) in histories.into_iter().enumerate() {
            let group = epochs.clone();
            let tx = tx.clone();
            std::thread::spawn(move || {
                let result = (|| {
                    let mut begin = 0;
                    for history in node_epochs {
                        let len = history.len() as u64;
                        if group.arrive(index, begin, history)? {
                            return Ok(true);
                        }
                        begin += len;
                    }
                    Ok(false)
                })();
                tx.send(result).unwrap();
            });
        }
        drop(tx);
        (0..2)
            .map(|_| {
                rx.recv_timeout(Duration::from_secs(3))
                    .expect("epoch coordination hung")
            })
            .collect()
    }

    #[test]
    fn quiet_suffix_spans_epochs_and_requires_actual_drain() {
        let group = Arc::new(Epochs::new(2, 1, 12, 3));
        let q = Activity {
            finished_idle: true,
            ..Activity::default()
        };
        let mut a = vec![vec![q; 4], vec![q; 4]];
        let mut b = a.clone();
        a[0][2].sent = 1;
        b[1][0].received = 1;
        let results = exercise(group.clone(), vec![a, b]);
        assert!(results.into_iter().all(|r| r.unwrap()));
        assert_eq!(group.completion().unwrap(), (8, 5));
    }

    #[test]
    fn quiet_suffix_crosses_epoch_boundary() {
        let group = Arc::new(Epochs::new(2, 1, 12, 3));
        let q = Activity {
            finished_idle: true,
            ..Activity::default()
        };
        let mut a = vec![vec![q; 4], vec![q; 4]];
        a[0][2].finished_idle = false;
        let results = exercise(group.clone(), vec![a.clone(), a]);
        assert!(results.into_iter().all(|r| r.unwrap()));
        assert_eq!(group.completion().unwrap(), (8, 3));
    }

    #[test]
    fn maximum_cycles_is_failure_for_every_participant() {
        let group = Arc::new(Epochs::new(2, 1, 4, 2));
        let a = vec![vec![Activity::default(); 4]];
        assert!(exercise(group.clone(), vec![a.clone(), a])
            .into_iter()
            .all(|r| r.is_err()));
        assert!(group.completion().is_err());
    }

    #[test]
    fn worker_panic_aborts_waiting_epoch_and_publishes_infinite_time() {
        let group = Arc::new(Epochs::new(2, 1, 12, 3));
        let (tx, rx) = mpsc::channel();
        let waiting = group.clone();
        std::thread::spawn(move || {
            tx.send(waiting.arrive(0, 0, vec![Activity::default(); 4]))
                .unwrap();
        });
        let mut time = TimeManager::new();
        checked_context(&mut time, &group, "failing worker", |_| -> Result<()> {
            panic!("bad frame")
        });
        assert!(rx
            .recv_timeout(Duration::from_secs(3))
            .expect("abort did not wake peer")
            .is_err());
        assert!(time.tick().is_infinite());
        assert!(group
            .completion()
            .unwrap_err()
            .to_string()
            .contains("bad frame"));
    }
}
