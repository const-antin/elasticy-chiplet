//! Versioned process-local Bluesim runtime, controlled through a Unix socket.
//! Frames use little-endian u32 words. Hello: magic/version/lanes/data_words/
//! config_words/width/height, plus nine transport descriptor words in v5 and
//! eleven in v7 (spill slice width/height follow).
//! Request: opcode/config_count/input_count/mask_words,
//! packed ready mask, config, then (lane,payload) records. Reply: magic/cycle_lo/
//! cycle_hi/status/mask_words/output_count, received mask, then output records.
//! Protocol v4/v5 location payload: node x/y, then scheduler-corner x/y; v7
//! appends the spill slice origin x/y and the neighbour mask (left, right,
//! top, bottom in bits 0..3).
//! Masks use ceil(lanes/32) words and zero padding; lane i is word i/32 bit i%32.
use anyhow::{bail, ensure, Context, Result};
use std::fs::{self, File};
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

const MAGIC: u32 = 0x4348_4c54;
const MAX_LANES: u32 = 1024;
/// Lanes a cache-backed node adds past its mesh edges: one request to the
/// shared L2 and one response back. Mirrors DamExtraLanes in
/// DamNodeProtocol.bsv and Design.cache_lanes_per_node in designs/design.py.
pub const CACHE_SEAM_LANES: u32 = 2;
static NEXT_SOCKET: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Debug)]
pub struct NodeHello {
    pub protocol_version: u32,
    pub lanes: u32,
    pub data_words: u32,
    pub config_words: u32,
    pub width: u32,
    pub height: u32,
    pub transport_mode: u32,
    pub data_bits: u32,
    pub control_bits: u32,
    pub data_vcs: u32,
    pub data_depth: u32,
    pub control_depth: u32,
    pub skid_slots: u32,
    pub grid_x: u32,
    pub grid_y: u32,
    /// v7: the node's slice of the PMU neighbor grid; spill lanes follow the
    /// transport lanes when it is nonzero.
    pub spill_width: u32,
    pub spill_height: u32,
}
impl NodeHello {
    /// Data and credit (or hybrid) planes: everything before the spill and
    /// cache seam lanes.
    fn transport_lanes(&self) -> u32 {
        (if self.transport_mode == 1 { 10 } else { 4 }) * (self.width + self.height)
    }

    fn lane_bits(&self, lane: u32) -> u32 {
        if self.protocol_version < 5 {
            return 1086;
        }
        // Spill payloads (PMU NoC and BFS messages) and cache seam beats are
        // only bounded by the envelope: the hello does not describe their widths.
        if lane >= self.transport_lanes() {
            return self.data_words * 32;
        }
        let plane = lane / (2 * (self.width + self.height));
        if plane == 0 {
            self.data_bits
        } else if self.transport_mode == 1 && plane == 4 {
            self.data_vcs + 3
        } else {
            self.control_bits
        }
    }

    fn validate_payload(&self, lane: u32, payload: &[u32]) -> Result<()> {
        let bits = self.lane_bits(lane) as usize;
        let used_words = bits.div_ceil(32);
        ensure!(
            bits % 32 == 0 || payload[used_words - 1] >> (bits % 32) == 0,
            "nonzero lane padding"
        );
        ensure!(
            payload[used_words..].iter().all(|word| *word == 0),
            "nonzero lane padding"
        );
        Ok(())
    }
}
#[derive(Debug)]
pub struct NodeReply {
    pub cycle: u64,
    pub status: u32,
    /// Off-chip credit wants this node raised, bit j per client (IO first, then
    /// PMU), carried in spare status bits. The chip-wide pool arbitrates them.
    pub offchip_read_wants: u8,
    pub offchip_write_wants: u8,
    pub received: Vec<bool>,
    pub outputs: Vec<(u32, Vec<u32>)>,
}

// Guards the path even when startup fails before a NodeWorker exists.
struct SocketPath(PathBuf);
impl Drop for SocketPath {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}
pub struct NodeWorker {
    pub hello: NodeHello,
    child: Child,
    stream: UnixStream,
    _socket: SocketPath,
    timeout: Duration,
    finished: bool,
    previous_cycle: Option<u64>,
    started: bool,
}
fn read_word(stream: &mut UnixStream) -> Result<u32> {
    let mut bytes = [0; 4];
    stream
        .read_exact(&mut bytes)
        .context("reading node frame")?;
    Ok(u32::from_le_bytes(bytes))
}
fn append_word(bytes: &mut Vec<u8>, word: u32) {
    bytes.extend_from_slice(&word.to_le_bytes());
}

impl NodeWorker {
    pub fn spawn(executable: &Path, run_dir: &Path, log: &Path) -> Result<Self> {
        Self::spawn_composed(executable,run_dir,log,false)
    }
    pub fn spawn_composed(executable: &Path, run_dir: &Path, log: &Path, composed: bool) -> Result<Self> {
        let seconds = std::env::var("DAM_NODE_TIMEOUT_SECS")
            .map(|s| s.parse::<u64>().context("invalid DAM_NODE_TIMEOUT_SECS"))
            .unwrap_or(Ok(60))?;
        ensure!(
            (1..=86400).contains(&seconds),
            "timeout must be 1..86400 seconds"
        );
        let timeout = Duration::from_secs(seconds);
        let executable = fs::canonicalize(executable).context("resolving node executable")?;
        let path = PathBuf::from(format!(
            "/tmp/dam-node-{}-{}.sock",
            std::process::id(),
            NEXT_SOCKET.fetch_add(1, Ordering::Relaxed)
        ));
        // Bind first: never remove another process's socket if the name already exists.
        let listener =
            UnixListener::bind(&path).with_context(|| format!("binding {}", path.display()))?;
        let socket_path = SocketPath(path);
        listener.set_nonblocking(true)?;
        let log_file = File::create(log).with_context(|| format!("creating {}", log.display()))?;
        let mut command = Command::new(&executable);
        if std::env::var("DAM_MOCK_TENSOR_WRITES").as_deref() == Ok("1") {
            command.arg("+mock-tensor-writes");
        }
        if std::env::var("DAM_TRACE_MEMORY_ADDRESSES").as_deref() == Ok("1") {
            command.arg("+trace-memory-addresses");
        }
        let mock_reads = std::env::var("DAM_MOCK_TENSOR_READS");
        if matches!(mock_reads.as_deref(), Ok("1") | Ok("address")) {
            command.arg("+mock-tensor-reads");
        }
        // Each mocked tile carries its address, so tests can check order.
        if mock_reads.as_deref() == Ok("address") {
            command.arg("+mock-tensor-reads-address");
        }
        let (preload_key, helper_name) = if cfg!(target_os = "macos") {
            ("DYLD_INSERT_LIBRARIES", "stackfix.dylib")
        } else {
            ("LD_PRELOAD", "stackfix.so")
        };
        let helper = executable.parent().unwrap().join(helper_name);
        if helper.is_file() {
            let mut preload = helper.into_os_string();
            if let Some(existing) = std::env::var_os(preload_key).filter(|value| !value.is_empty())
            {
                preload.push(":");
                preload.push(existing);
            }
            command.env(preload_key, preload);
        }
        let mut child = command
            .current_dir(run_dir)
            .env("DAM_NODE_SOCKET", &socket_path.0)
            .stdin(Stdio::null())
            .stdout(Stdio::from(log_file.try_clone()?))
            .stderr(Stdio::from(log_file))
            .spawn()
            .context("starting node worker")?;
        let startup = (|| -> Result<(UnixStream, NodeHello)> {
            let start = Instant::now();
            let mut stream = loop {
                match listener.accept() {
                    Ok((stream, _)) => break stream,
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {}
                    Err(error) => return Err(error.into()),
                }
                if let Some(status) = child.try_wait()? {
                    bail!(
                        "node exited before connecting: {status}; see {}",
                        log.display()
                    );
                }
                ensure!(
                    start.elapsed() < timeout,
                    "timed out waiting for node connection; see {}",
                    log.display()
                );
                std::thread::sleep(Duration::from_millis(10));
            };
            // macOS accept inherits O_NONBLOCK from the listening socket.
            stream.set_nonblocking(false)?;
            stream.set_read_timeout(Some(timeout))?;
            stream.set_write_timeout(Some(timeout))?;
            ensure!(read_word(&mut stream)? == MAGIC, "invalid node hello magic");
            let version = read_word(&mut stream)?;
            ensure!(
                (3..=9).contains(&version),
                "unsupported node protocol version"
            );
            let mut hello = NodeHello {
                protocol_version: version,
                lanes: read_word(&mut stream)?,
                data_words: read_word(&mut stream)?,
                config_words: read_word(&mut stream)?,
                width: read_word(&mut stream)?,
                height: read_word(&mut stream)?,
                transport_mode: 0,
                data_bits: 1086,
                control_bits: 1086,
                data_vcs: 0,
                data_depth: 0,
                control_depth: 0,
                skid_slots: 0,
                grid_x: 0,
                grid_y: 0,
                spill_width: 0,
                spill_height: 0,
            };
            if version >= 5 {
                hello.transport_mode = read_word(&mut stream)?;
                hello.data_bits = read_word(&mut stream)?;
                hello.control_bits = read_word(&mut stream)?;
                hello.data_vcs = read_word(&mut stream)?;
                hello.data_depth = read_word(&mut stream)?;
                hello.control_depth = read_word(&mut stream)?;
                hello.skid_slots = read_word(&mut stream)?;
                hello.grid_x = read_word(&mut stream)?;
                hello.grid_y = read_word(&mut stream)?;
            }
            if version >= 7 {
                hello.spill_width = read_word(&mut stream)?;
                hello.spill_height = read_word(&mut stream)?;
            }
            ensure!(
                (1..=64).contains(&hello.width) && (1..=64).contains(&hello.height),
                "invalid node geometry {}x{}",
                hello.width,
                hello.height
            );
            // The mesh lane count is derived from geometry, as before. A
            // cache-backed node has two lanes beyond that -- a request and a
            // response to the shared L2 -- which it reports in the hello; the
            // wire format is unchanged, so nothing here needs a new version.
            //
            // A fabric node adds one seam pair; the L2 node adds a pair per
            // fabric node, so the total is not a fixed offset from the mesh
            // figure. Checked as "at least the mesh lanes, and the excess is
            // whole pairs" rather than an exact match: that still catches a
            // node built for the wrong geometry, which is what this check
            // exists for, without hard-coding how many seams a node may have.
            let mesh_lanes =
                (if hello.transport_mode == 1 { 10 } else { 4 }) * (hello.width + hello.height);
            ensure!(
                (hello.spill_width == 0) == (hello.spill_height == 0)
                    && hello.spill_width <= 64
                    && hello.spill_height <= 64,
                "invalid spill slice {}x{}",
                hello.spill_width,
                hello.spill_height
            );
            let fixed_lanes = mesh_lanes + (if version >= 9 { 14 } else { 12 }) * (hello.spill_width + hello.spill_height);
            // v9+ nodes may append odd extra lanes (a 5-lane gateway port and/or
            // a single wide-credit lane); fabric.rs validates the exact breakdown
            // against model metadata.
            ensure!(
                hello.lanes >= fixed_lanes
                    && (composed || version >= 9 || (hello.lanes - fixed_lanes) % CACHE_SEAM_LANES == 0)
                    && hello.lanes <= MAX_LANES,
                "invalid node lane count {} (mesh and spill {} plus whole seam pairs)",
                hello.lanes,
                fixed_lanes
            );
            ensure!(
                (1..=4096).contains(&hello.config_words),
                "invalid config width"
            );
            if version < 5 {
                ensure!(
                    hello.data_words == 34,
                    "unsupported node packed vector widths"
                );
            } else {
                ensure!(hello.transport_mode <= 1, "invalid transport mode");
                ensure!(
                    (1..=4096).contains(&hello.data_words),
                    "invalid data envelope"
                );
                let capacity = hello.data_words * 32;
                ensure!(
                    (1..=capacity).contains(&hello.data_bits)
                        && (1..=capacity).contains(&hello.control_bits),
                    "invalid v5 lane widths"
                );
                ensure!(
                    hello.grid_x > 0
                        && hello.grid_y > 0
                        && hello.grid_x <= 64
                        && hello.grid_y <= 64,
                    "invalid v5 mesh bounds"
                );
                if hello.transport_mode == 0 {
                    ensure!(
                        hello.data_vcs == 0
                            && hello.data_depth == 0
                            && hello.control_depth == 0
                            && hello.skid_slots == 0,
                        "invalid legacy transport descriptor"
                    );
                } else {
                    ensure!(
                        (2..=32).contains(&hello.data_vcs)
                            && hello.data_depth > 0
                            && hello.control_depth >= 2
                            && hello.skid_slots >= hello.data_vcs
                            && hello.skid_slots % hello.data_vcs == 0,
                        "invalid hybrid transport descriptor"
                    );
                }
                let maximum =
                    hello
                        .data_bits
                        .max(hello.control_bits)
                        .max(if hello.transport_mode == 1 {
                            hello.data_vcs + 3
                        } else {
                            0
                        });
                // v7+ envelopes use a fixed shared WireBits across grid sizes,
                // spill lanes, and wide-credit lanes.
                ensure!(
                    hello.data_words >= maximum.div_ceil(32),
                    "truncated data envelope"
                );
                ensure!(
                    hello.data_words == maximum.div_ceil(32) || version >= 7,
                    "nonminimal v5 data envelope"
                );
            }
            Ok((stream, hello))
        })();
        let (stream, hello) = match startup {
            Ok(pair) => pair,
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(error);
            }
        };
        Ok(Self {
            hello,
            child,
            stream,
            _socket: socket_path,
            timeout,
            finished: false,
            previous_cycle: None,
            started: false,
        })
    }
    pub fn pid(&self) -> u32 {
        self.child.id()
    }

    /// The first hardware cycle is a one-time acknowledged coordinate update.
    pub fn set_location(&mut self, x: u32, y: u32) -> Result<NodeReply> {
        self.set_placement(x, y, x, y, [0, 0, 0])
    }

    /// Relocate a node slice without treating its origin as a scheduler port.
    /// `spill` is the slice origin x/y in the chip's neighbor grid and the
    /// present-neighbour mask; only v7 models have spill lanes to place.
    pub fn set_placement(
        &mut self,
        x: u32,
        y: u32,
        corner_x: u32,
        corner_y: u32,
        spill: [u32; 3],
    ) -> Result<NodeReply> {
        let ready = vec![false; self.hello.lanes as usize];
        ensure!(
            self.hello.protocol_version >= 7 || spill == [0, 0, 0],
            "a pre-v7 model has no spill lanes to place"
        );
        if self.hello.protocol_version == 3 {
            ensure!(corner_x == x && corner_y == y, "v3 cannot relocate a chip slice");
            self.step(4, &[x, y], &[], &ready, 0)
        } else if self.hello.protocol_version >= 7 {
            self.step(4, &[x, y, corner_x, corner_y, spill[0], spill[1], spill[2]], &[], &ready, 0)
        } else {
            self.step(4, &[x, y, corner_x, corner_y], &[], &ready, 0)
        }
    }

    pub fn step(
        &mut self,
        opcode: u32,
        config: &[u32],
        inputs: &[(u32, Vec<u32>)],
        ready: &[bool],
        offchip_grants: u32,
    ) -> Result<NodeReply> {
        ensure!(!self.finished, "node already finished");
        ensure!(
            opcode <= 2 || opcode == 4 || (opcode == 5 && self.hello.protocol_version >= 8),
            "step opcode must be 0, 1, 2, 4, or (v8) 5"
        );
        ensure!(
            (self.previous_cycle.is_none()) == (opcode == 4),
            "location must be exactly the first hardware cycle"
        );
        ensure!(
            !self.started || (opcode != 1 && opcode != 2),
            "configuration/start after start"
        );
        ensure!(
            ready.len() == self.hello.lanes as usize,
            "ready vector length mismatch"
        );
        ensure!(
            config.len()
                == if opcode == 1 {
                    self.hello.config_words as usize
                } else if opcode == 4 {
                    match self.hello.protocol_version {
                        3 => 2,
                        7.. => 7,
                        _ => 4,
                    }
                } else {
                    0
                },
            "invalid config length for opcode {opcode}"
        );
        ensure!(
            inputs.len() <= self.hello.lanes as usize && (opcode == 0 || inputs.is_empty()),
            "invalid input count/opcode"
        );
        if opcode == 4 {
            ensure!(
                self.hello.protocol_version == 3 || (config[2] <= config[0] && config[3] <= config[1]),
                "scheduler corner exceeds node origin"
            );
            ensure!(
                !ready.iter().any(|b| *b),
                "location request must have zero ready mask"
            );
            // Keep local validation identical to node_bridge.cpp: only v9
            // widened global coordinates to seven bits. Reject before sending
            // a frame so a bad caller argument leaves the worker usable.
            let coordinate_capacity = if self.hello.protocol_version >= 9 { 128 } else { 64 };
            ensure!(
                config[0] <= coordinate_capacity - self.hello.width
                    && config[1] <= coordinate_capacity - self.hello.height,
                "location exceeds coordinate capacity"
            );
            if self.hello.protocol_version >= 7 {
                ensure!(
                    config[4] <= 0xFFFF && config[5] <= 0xFFFF && config[6] <= 0xF,
                    "invalid spill placement"
                );
                ensure!(
                    self.hello.spill_width > 0 || config[4..] == [0, 0, 0],
                    "spill placement for a node without spill lanes"
                );
            }
        }
        let mask_words = (self.hello.lanes as usize + 31) / 32;
        let mut input_mask = vec![false; ready.len()];
        let mut bytes = Vec::new();
        for word in [opcode, config.len() as u32, inputs.len() as u32, mask_words as u32] {
            append_word(&mut bytes, word);
        }
        // Only v6 has the chip-wide off-chip grants word. Older models predate
        // the pool and would read it as part of the ready mask.
        if self.hello.protocol_version >= 6 {
            append_word(&mut bytes, offchip_grants);
        }
        for word in pack_mask(ready) {
            append_word(&mut bytes, word);
        }
        for &word in config {
            append_word(&mut bytes, word);
        }
        for (lane, payload) in inputs {
            ensure!(*lane < self.hello.lanes, "invalid input lane {lane}");
            ensure!(!input_mask[*lane as usize], "duplicate input lane {lane}");
            ensure!(
                payload.len() == self.hello.data_words as usize,
                "invalid payload width"
            );
            self.hello.validate_payload(*lane, payload)?;
            input_mask[*lane as usize] = true;
            append_word(&mut bytes, *lane);
            for &word in payload {
                append_word(&mut bytes, word);
            }
        }
        // Local validation above leaves a usable worker. Once bytes are sent,
        // a malformed/partial reply poisons the stream and immediately reaps it.
        let reply = self.exchange(&bytes, opcode, &input_mask, ready);
        if let Err(error) = reply {
            // EOF can precede process reaping briefly. Preserve the worker's
            // own exit status before cleanup kills any still-live process.
            let mut status = self.child.try_wait();
            for _ in 0..10 {
                if !matches!(status, Ok(None)) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(5));
                status = self.child.try_wait();
            }
            let exit = match status {
                Ok(Some(status)) => status.to_string(),
                Ok(None) => "still running".to_owned(),
                Err(error) => format!("could not query status: {error}"),
            };
            let context = format!(
                "worker pid {} after cycle {:?}, status before cleanup: {}",
                self.child.id(),
                self.previous_cycle,
                exit
            );
            self.terminate();
            return Err(error.context(context));
        }
        if reply.is_ok() && opcode == 2 {
            self.started = true;
        }
        reply
    }

    fn exchange(
        &mut self,
        request: &[u8],
        opcode: u32,
        inputs: &[bool],
        ready: &[bool],
    ) -> Result<NodeReply> {
        self.stream
            .write_all(request)
            .context("writing node request")?;
        ensure!(
            read_word(&mut self.stream)? == MAGIC,
            "invalid node reply magic"
        );
        let lo = read_word(&mut self.stream)? as u64;
        let cycle = lo | ((read_word(&mut self.stream)? as u64) << 32);
        let status = read_word(&mut self.stream)?;
        // Bits 8..23 carry off-chip credit wants for the chip-wide pool
        // (GH #49); 6..7 and 24..31 remain reserved.
        // Bits 8..23 carry off-chip credit wants from v6 (GH #49); 6..7 and
        // 24..31 remain reserved, and pre-v6 models must leave 6..31 clear.
        // v8 acknowledges the final statistics command (opcode 5) in bit 6.
        let reserved = match self.hello.protocol_version {
            8.. => !0x00FF_FF7F,
            6 | 7 => !0x00FF_FF3F,
            _ => !63,
        };
        ensure!(status & reserved == 0, "unknown node status bits");
        ensure!(
            (status & 64 != 0) == (opcode == 5),
            "final statistics command was not acknowledged"
        );
        let expected_ack = match opcode {
            1 => 8,
            2 => 16,
            4 => 32,
            _ => 0,
        };
        ensure!(
            status & 56 == expected_ack,
            "hardware command {opcode} was not acknowledged"
        );
        let words = read_word(&mut self.stream)? as usize;
        ensure!(
            words == (ready.len() + 31) / 32,
            "reply mask width mismatch"
        );
        let count = read_word(&mut self.stream)?;
        ensure!(count <= self.hello.lanes, "too many node outputs");
        let mut received = vec![false; ready.len()];
        for w in 0..words {
            let bits = read_word(&mut self.stream)?;
            for b in 0..32 {
                let lane = w * 32 + b;
                if bits & (1u32 << b) != 0 {
                    ensure!(
                        lane < inputs.len() && inputs[lane],
                        "node acknowledged unsent input"
                    );
                    received[lane] = true;
                }
            }
        }
        // Credit-backed hybrid lanes must be accepted; spill lanes may refuse.
        let transport = self.hello.transport_lanes() as usize;
        ensure!(
            self.hello.protocol_version < 5
                || self.hello.transport_mode != 1
                || received[..transport] == inputs[..transport],
            "hybrid input was not acknowledged"
        );
        ensure!(
            cycle == self.previous_cycle.map_or(0, |previous| previous + 1),
            "non-consecutive node cycle {cycle}"
        );
        let mut outputs = Vec::with_capacity(count as usize);
        let mut seen = vec![false; ready.len()];
        for _ in 0..count {
            let lane = read_word(&mut self.stream)?;
            ensure!(lane < self.hello.lanes, "invalid output lane {lane}");
            ensure!(
                ready[lane as usize] && !seen[lane as usize],
                "unready/duplicate output lane {lane}"
            );
            seen[lane as usize] = true;
            let mut payload = Vec::with_capacity(self.hello.data_words as usize);
            for _ in 0..self.hello.data_words {
                payload.push(read_word(&mut self.stream)?);
            }
            self.hello.validate_payload(lane, &payload)?;
            outputs.push((lane, payload));
        }
        self.previous_cycle = Some(cycle);
        Ok(NodeReply {
            cycle,
            status,
            offchip_read_wants: if self.hello.protocol_version >= 6 { ((status >> 8) & 0xFF) as u8 } else { 0 },
            offchip_write_wants: if self.hello.protocol_version >= 6 { ((status >> 16) & 0xFF) as u8 } else { 0 },
            received,
            outputs,
        })
    }

    /// Ask a v8 node to print its final counters, once, after collective
    /// completion. Older models have no statistics command; this is a no-op.
    pub fn request_statistics(&mut self) -> Result<()> {
        if self.hello.protocol_version < 8 {
            return Ok(());
        }
        ensure!(self.started, "final statistics require a started node");
        let ready = vec![false; self.hello.lanes as usize];
        self.step(5, &[], &[], &ready, 0)?;
        Ok(())
    }

    pub fn finish(&mut self) -> Result<()> {
        if self.finished {
            return Ok(());
        }
        let result = self.finish_inner();
        if result.is_err() {
            self.terminate();
        }
        result
    }

    fn finish_inner(&mut self) -> Result<()> {
        let words = (self.hello.lanes + 31) / 32;
        let mut bytes = Vec::new();
        // The off-chip grants word is part of every v6 request header, shutdown
        // included; omitting it desynchronises the frame and the node hangs.
        for word in [3, 0, 0, words] {
            append_word(&mut bytes, word);
        }
        if self.hello.protocol_version >= 6 {
            append_word(&mut bytes, 0);
        }
        for _ in 0..words {
            append_word(&mut bytes, 0);
        }
        self.stream
            .write_all(&bytes)
            .context("sending node shutdown")?;
        let start = Instant::now();
        loop {
            if let Some(status) = self.child.try_wait()? {
                self.finished = true;
                let _ = fs::remove_file(&self._socket.0);
                ensure!(status.success(), "node shutdown failed: {status}");
                return Ok(());
            }
            ensure!(
                start.elapsed() < self.timeout,
                "timed out waiting for node shutdown"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    fn terminate(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        self.finished = true;
        let _ = fs::remove_file(&self._socket.0);
    }
}

fn pack_mask(mask: &[bool]) -> Vec<u32> {
    let mut words = vec![0; (mask.len() + 31) / 32];
    for (lane, bit) in mask.iter().enumerate() {
        if *bit {
            words[lane / 32] |= 1u32 << (lane % 32);
        }
    }
    words
}

impl Drop for NodeWorker {
    fn drop(&mut self) {
        if !self.finished {
            self.terminate();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn masks_cross_word_and_64_bit_boundaries() {
        let mut bits = vec![false; 88];
        for i in [0, 31, 32, 63, 64, 87] {
            bits[i] = true;
        }
        assert_eq!(
            pack_mask(&bits),
            vec![0x8000_0001, 0x8000_0001, 0x0080_0001]
        );
    }
}
