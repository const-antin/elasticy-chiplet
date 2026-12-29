//! Lockstep hardware clocks and bounded DAM channels with native or process workers.
mod native;
mod read_arbiter;
mod mesh;
use anyhow::{bail, ensure, Context, Result};
use dam::{
    channel::{ChannelElement, EnqueueStatus, PeekResult},
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    structures::Time,
    types::DAMType,
    utility_contexts::FunctionContext,
};
use serde::Deserialize;
use serde_json::json;
use std::{
    fs::{self, File},
    io::{BufWriter, Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    process::{Child, Command},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
const MAGIC: u32 = 0x4f504552;
#[derive(Clone, Debug, Default)]
struct Token(Vec<u32>);
impl DAMType for Token {
    fn dam_size(&self) -> usize {
        self.0.len() * 32
    }
}
#[derive(Clone, Deserialize)]
struct Node {
    id: usize,
    kind: String,
    model: PathBuf,
    config: Vec<u32>,
    #[serde(default)]
    file_path: String,
    #[serde(default)]
    metadata_io: bool,
    #[serde(default)]
    read_client: Option<read_arbiter::Client>,
    #[serde(default)]
    hold_output_until: u64,
    #[serde(default)]
    chiplet: Option<usize>,
}
#[derive(Clone, Deserialize)]
struct Link {
    channel: usize,
    source: usize,
    source_port: usize,
    target: usize,
    target_port: usize,
    #[serde(default)]
    depth: Option<usize>,
    #[serde(default)]
    route: Vec<(usize,usize)>,
}
fn default_no_transfer_cycles() -> u64 {
    5000
}
#[derive(Deserialize)]
struct Config {
    nodes: Vec<Node>,
    links: Vec<Link>,
    data_dir: PathBuf,
    run_dir: PathBuf,
    depth: usize,
    latency: u64,
    max_cycles: u64,
    #[serde(default = "default_no_transfer_cycles")]
    no_transfer_cycles: u64,
    timeout_secs: u64,
    // Older saved runs retain their original cold-start timing.
    #[serde(default)]
    warmup_cycles: u64,
    #[serde(default)]
    bluesim: Option<Bluesim>,
    #[serde(default)]
    native: bool,
    #[serde(default = "default_threads")]
    threads: usize,
    #[serde(default = "default_trace")]
    trace: bool,
    #[serde(default)]
    mock_tensor_io: bool,
    #[serde(default)]
    read_chiplets: Option<usize>,
    #[serde(default = "default_read_credits")]
    read_credits: usize,
    #[serde(default)]
    mesh_hop_cycles: Option<u64>,
    #[serde(default)]
    mesh_columns: Option<usize>,
    #[serde(default)]
    completion_sinks: Vec<(usize,u64)>,
}
#[derive(Deserialize)]
struct Bluesim {
    interpreter: PathBuf,
    script: PathBuf,
}
fn default_read_credits() -> usize { 1 }
fn default_threads() -> usize {
    8
}
fn default_trace() -> bool {
    true
}
struct Request {
    opcode: u32,
    inputs: Vec<(usize, Token)>,
    ready: u32,
}
struct Reply {
    accepted: u32,
    outputs: Vec<(usize, Token)>,
    status: u32,
}
struct Worker {
    child: Child,
    socket: UnixStream,
    path: PathBuf,
    cycle: u64,
    log: PathBuf,
}
fn words(bytes: &[u8]) -> Vec<u32> {
    bytes
        .chunks_exact(4)
        .map(|b| u32::from_le_bytes(b.try_into().unwrap()))
        .collect()
}
fn read_words(s: &mut UnixStream, n: usize) -> Result<Vec<u32>> {
    let mut b = vec![0; n * 4];
    s.read_exact(&mut b)?;
    Ok(words(&b))
}
fn write_words(s: &mut UnixStream, w: &[u32]) -> Result<()> {
    let b: Vec<_> = w.iter().flat_map(|v| v.to_le_bytes()).collect();
    s.write_all(&b)?;
    Ok(())
}
fn progress(c: &Config, value: serde_json::Value) -> Result<()> {
    fs::write(
        c.run_dir.join("progress.json"),
        serde_json::to_vec_pretty(&value)?,
    )?;
    eprintln!("operator progress: {value}");
    Ok(())
}
impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = fs::remove_file(&self.path);
    }
}
impl Worker {
    fn spawn(n: &Node, index: usize, c: &Config) -> Result<Self> {
        let path = PathBuf::from(format!(
            "/tmp/elasticy-op-{}-{index}.sock",
            std::process::id()
        ));
        let listener = UnixListener::bind(&path)?;
        listener.set_nonblocking(true)?;
        let log = c.run_dir.join(format!("node-{index}-{}.log", n.kind));
        let logfile = File::create(&log)?;
        // The generated shell launcher probes BLUESPECDIR by spawning another
        // interpreter for every instance. Resolve it once in the Python driver.
        let mut command = if let Some(bluesim) = &c.bluesim {
            let mut command = Command::new(&bluesim.interpreter);
            command
                .arg(&bluesim.script)
                .args(["-quiet", "--"])
                .arg(n.model.with_extension("so"))
                .args(["mkOperator", "--script_name", "operator"]);
            command
        } else {
            Command::new(&n.model)
        };
        command
            .current_dir(&c.data_dir)
            .env("ELASTICY_OPERATOR_SOCKET", &path)
            .stdout(logfile.try_clone()?)
            .stderr(logfile);
        if c.mock_tensor_io && !n.metadata_io {
            command.args(["+mock-tensor-reads", "+mock-tensor-writes"]);
        }
        let helper = n
            .model
            .parent()
            .unwrap()
            .join(if cfg!(target_os = "macos") {
                "stackfix.dylib"
            } else {
                "stackfix.so"
            });
        if helper.exists() {
            command.env(
                if cfg!(target_os = "macos") {
                    "DYLD_INSERT_LIBRARIES"
                } else {
                    "LD_PRELOAD"
                },
                helper,
            );
        }
        // Explicitly disable inherited simulation shortcuts.
        for key in [
            "DAM_MOCK_TENSOR_READS",
            "DAM_MOCK_TENSOR_WRITES",
            "DAM_MEMORY_VARIANT",
        ] {
            command.env_remove(key);
        }
        let mut child = command
            .spawn()
            .with_context(|| format!("starting {}", n.model.display()))?;
        let start = Instant::now();
        let socket = loop {
            match listener.accept() {
                Ok((s, _)) => break s,
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
                Err(e) => {
                    let _ = child.kill();
                    let _ = child.wait();
                    let _ = fs::remove_file(&path);
                    return Err(e.into());
                }
            }
            if let Some(status) = child.try_wait()? {
                let _ = fs::remove_file(&path);
                bail!(
                    "operator {} exited at startup: {status}; see {}",
                    n.id,
                    log.display()
                );
            }
            if start.elapsed() > Duration::from_secs(60) {
                let _ = child.kill();
                let _ = child.wait();
                let _ = fs::remove_file(&path);
                bail!("operator startup timeout: {}", n.id)
            }
            std::thread::sleep(Duration::from_millis(5));
        };
        let mut worker = Self {
            child,
            socket,
            path,
            cycle: 0,
            log,
        };
        // Darwin inherits O_NONBLOCK from the listening socket.
        worker.socket.set_nonblocking(false)?;
        worker
            .socket
            .set_read_timeout(Some(Duration::from_secs(60)))?;
        worker
            .socket
            .set_write_timeout(Some(Duration::from_secs(60)))?;
        let hello = read_words(&mut worker.socket, 4)?;
        ensure!(
            hello[0] == MAGIC
                && hello[1] == 1
                && hello[2] > 0
                && hello[2] <= 2048
                && hello[3] > 0
                && hello[3] <= 16384,
            "invalid hardware descriptor"
        );
        ensure!(
            n.config.len() == 512,
            "configuration envelope must contain 512 words"
        );
        let used = (hello[3] as usize).div_ceil(32);
        ensure!(
            n.config[used..].iter().all(|x| *x == 0),
            "configuration exceeds compiled ABI"
        );
        Ok(worker)
    }
    fn step(
        &mut self,
        opcode: u32,
        config: &[u32],
        inputs: &[(usize, Token)],
        ready: u32,
    ) -> Result<Reply> {
        let mask = inputs.iter().fold(0, |m, (p, _)| m | (1 << p));
        write_words(&mut self.socket, &[opcode, mask, ready])?;
        if opcode == 1 {
            write_words(&mut self.socket, config)?;
        }
        for (_, t) in inputs {
            ensure!(t.0.len() == 64, "token envelope width");
            write_words(&mut self.socket, &t.0)?;
        }
        let h = read_words(&mut self.socket, 6).with_context(|| {
            format!(
                "hardware exchange at cycle {}; see {}",
                self.cycle,
                self.log.display()
            )
        })?;
        ensure!(
            h[0] == MAGIC && (h[1] as u64 | ((h[2] as u64) << 32)) == self.cycle,
            "hardware/DAM clock drift"
        );
        ensure!(
            h[3] & !mask == 0 && h[4] & !ready == 0,
            "hardware acknowledged unoffered input/output"
        );
        let mut outputs = Vec::new();
        for p in 0..4 {
            if h[4] & (1 << p) != 0 {
                outputs.push((p, Token(read_words(&mut self.socket, 64)?)));
            }
        }
        self.cycle += 1;
        Ok(Reply {
            accepted: h[3],
            outputs,
            status: h[5],
        })
    }
    fn finish(&mut self) -> Result<()> {
        self.step(2, &[], &[], 0)?;
        let start = Instant::now();
        loop {
            if let Some(s) = self.child.try_wait()? {
                ensure!(s.success(), "hardware exited {s}");
                break;
            }
            ensure!(
                start.elapsed() < Duration::from_secs(10),
                "hardware shutdown timed out"
            );
            std::thread::sleep(Duration::from_millis(5));
        }
        let text = fs::read_to_string(&self.log)?;
        ensure!(
            !["FATAL", "Error:", "ERROR:"]
                .iter()
                .any(|s| text.contains(s)),
            "hardware log reported failure: {}",
            self.log.display()
        );
        Ok(())
    }
}
enum Backend {
    Process(Vec<Worker>),
    Native(native::Pool),
}
impl Backend {
    fn step(&mut self, requests: &[Request], nodes: &[Node]) -> Result<Vec<Reply>> {
        match self {
            Self::Native(pool) => pool.step(requests),
            Self::Process(workers) => workers
                .iter_mut()
                .zip(requests)
                .zip(nodes)
                .map(|((worker, r), n)| {
                    worker
                        .step(r.opcode, &n.config, &r.inputs, r.ready)
                        .with_context(|| format!("node {} ({})", n.id, n.kind))
                })
                .collect(),
        }
    }
    fn finish(&mut self, nodes: &[Node], directory: &std::path::Path) -> Result<()> {
        match self {
            Self::Process(workers) => {
                for worker in workers {
                    worker.finish()?;
                }
            }
            Self::Native(pool) => {
                let requests: Vec<_> = nodes
                    .iter()
                    .map(|_| Request {
                        opcode: 2,
                        inputs: Vec::new(),
                        ready: 0,
                    })
                    .collect();
                pool.step(&requests)?;
                for (i, n) in nodes.iter().enumerate() {
                    let log = directory.join(format!("node-{i}-{}.log", n.kind));
                    let text = fs::read_to_string(&log)?;
                    ensure!(
                        !["FATAL", "Error:", "ERROR:"]
                            .iter()
                            .any(|s| text.contains(s)),
                        "hardware log reported failure: {}",
                        log.display()
                    );
                }
            }
        }
        Ok(())
    }
}
fn run(c: Config) -> Result<serde_json::Value> {
    ensure!(
        !c.nodes.is_empty() && c.depth > 0 && c.latency > 0 && c.max_cycles > 0,
        "nodes, depth, latency and cycle limit must be positive"
    );
    fs::create_dir_all(&c.run_dir)?;
    let count = c.nodes.len();
    let mut incoming = vec![vec![None; 4]; count];
    let mut outgoing = incoming.clone();
    for (i, l) in c.links.iter().enumerate() {
        ensure!(
            l.source < count && l.target < count && l.source_port < 4 && l.target_port < 4,
            "bad link endpoint"
        );
        ensure!(
            incoming[l.target][l.target_port].replace(i).is_none()
                && outgoing[l.source][l.source_port].replace(i).is_none(),
            "duplicate link endpoint"
        );
    }
    for &(i,n) in &c.completion_sinks {ensure!(i<count&&n>0,"invalid completion sink");}
    if c.mesh_hop_cycles.is_some(){
     let columns=c.mesh_columns.context("mesh_columns required")?;ensure!(columns>0,"zero mesh columns");
     for link in &c.links {
      let mut at=c.nodes[link.source].chiplet.context("mesh source owner missing")?;
      let dest=c.nodes[link.target].chiplet.context("mesh target owner missing")?;
      for &(a,b) in &link.route {ensure!(at==a&&(a/columns).abs_diff(b/columns)+(a%columns).abs_diff(b%columns)==1,"non-neighbor or discontinuous mesh route");at=b;}
      ensure!(at==dest,"mesh route does not reach owner");
     }
    }
    let startup_start = Instant::now();
    let mut backend = if c.native {
        // All file paths used by the BSV models are relative to this run's data.
        // Change once before creating worker threads; never chdir per instance.
        std::env::set_current_dir(&c.data_dir)?;
        Backend::Native(native::Pool::new(&c)?)
    } else {
        let mut workers = Vec::with_capacity(count);
        progress(
            &c,
            json!({"phase":"startup","workers":0,"total_workers":count,"wall_secs":0}),
        )?;
        let mut last_progress = Instant::now();
        let startup_jobs = std::thread::available_parallelism()
            .map(|n| n.get().min(16))
            .unwrap_or(1);
        for (batch_index, nodes) in c.nodes.chunks(startup_jobs).enumerate() {
            let batch: Result<Vec<Worker>> = std::thread::scope(|scope| {
                let handles: Vec<_> = nodes
                    .iter()
                    .enumerate()
                    .map(|(offset, n)| {
                        let index = batch_index * startup_jobs + offset;
                        let config = &c;
                        scope.spawn(move || {
                            Worker::spawn(n, index, config)
                                .with_context(|| format!("starting worker {index} of {count}"))
                        })
                    })
                    .collect();
                handles
                    .into_iter()
                    .map(|handle| {
                        handle.join().unwrap_or_else(|_| {
                            Err(anyhow::anyhow!("worker startup thread panicked"))
                        })
                    })
                    .collect()
            });
            workers.extend(batch?);
            if last_progress.elapsed() >= Duration::from_secs(5) || workers.len() == count {
                progress(
                    &c,
                    json!({"phase":"startup","workers":workers.len(),"total_workers":count,"parallel_startups":startup_jobs,"wall_secs":startup_start.elapsed().as_secs_f64()}),
                )?;
                last_progress = Instant::now();
            }
        }
        Backend::Process(workers)
    };
    // Optional diagnostic reset clocks, before configuration or graph traffic.
    // This separates power-on memory initialization from layer execution.
    let reset_warmup_cycles: u64 = std::env::var("ELASTICY_RESET_WARMUP_CYCLES")
        .unwrap_or_else(|_| "0".into()).parse().context("invalid reset warmup")?;
    for _ in 0..reset_warmup_cycles {
        let requests: Vec<_> = (0..count).map(|_| Request {
            opcode: 0, inputs: Vec::new(), ready: if c.read_chiplets.is_some() {1<<8} else {0},
        }).collect();
        backend.step(&requests, &c.nodes)?;
    }
    // Configuration acceptance is distinct from internal PMU application.
    // Without reset warmup, its pending initialization overlaps graph execution.
    let startup_wall_secs = startup_start.elapsed().as_secs_f64();
    let configuration_start = Instant::now();
    progress(
        &c,
        json!({"phase":"configuration","workers":count,"startup_wall_secs":startup_wall_secs}),
    )?;
    let mut configured = vec![false; count];
    let mut configuration_cycles = 0;
    for _ in 0..10000 {
        let requests: Vec<_> = configured
            .iter()
            .map(|done| Request {
                opcode: if *done { 0 } else { 1 },
                inputs: Vec::new(),
                ready: if c.read_chiplets.is_some() {1<<8} else {0},
            })
            .collect();
        let replies = backend.step(&requests, &c.nodes)?;
        configuration_cycles += 1;
        for (i, r) in replies.iter().enumerate() {
            configured[i] |= r.status & 1 != 0;
        }
        if configured.iter().all(|x| *x) {
            break;
        }
    }
    ensure!(
        configured.iter().all(|x| *x),
        "hardware configuration never accepted"
    );
    let configuration_wall_secs = configuration_start.elapsed().as_secs_f64();
    let warmup_start = Instant::now();
    if c.warmup_cycles > 0 {
        progress(&c,json!({"phase":"warmup","cycles":c.warmup_cycles}))?;
        for _ in 0..c.warmup_cycles {
            let requests: Vec<_> = (0..count).map(|_| Request {
                opcode: 0, inputs: Vec::new(), ready: if c.read_chiplets.is_some() {1<<8} else {0},
            }).collect();
            let replies=backend.step(&requests, &c.nodes)?;
            ensure!(replies.iter().all(|r|r.accepted==0 && r.outputs.is_empty()),
                "graph traffic escaped during warmup");
        }
    }
    let warmup_wall_secs = warmup_start.elapsed().as_secs_f64();
    let mut program = ProgramBuilder::default();
    let mut context = FunctionContext::new();
    let mut senders = Vec::new();
    let mut receivers = Vec::new();
    for link in &c.links {
        let depth=link.depth.unwrap_or(c.depth);
        ensure!(depth>0,"link depth must be positive");
        let (tx, rx) = program.bounded::<Token>(depth);
        tx.attach_sender(&context);
        rx.attach_receiver(&context);
        senders.push(tx);
        receivers.push(rx);
    }
    let result = Arc::new(Mutex::new(None));
    let saved = result.clone();
    context.set_run(move |time|{
  let outcome=(||->Result<serde_json::Value>{
   let mut trace = if c.trace { Some(BufWriter::new(File::create(c.run_dir.join("trace.jsonl"))?)) } else { None };
   let mut occupancy=vec![0usize;c.links.len()];let mut peaks=occupancy.clone();
   let mut sent=vec![0u64;count];let mut received=sent.clone();let mut full=sent.clone();
   let mut first_send=vec![u64::MAX;count];let mut last_send=vec![0u64;count];
   let mut first_recv=vec![u64::MAX;count];let mut last_recv=vec![0u64;count];
   let mut layer_end:Option<(u64,f64)>=None;let mut quiet=0;let start=Instant::now();let mut last_progress=Instant::now();
   let mut no_transfer=0u64;
   let cycle_profile=std::env::var_os("ELASTICY_CYCLE_PROFILE").is_some();
   let mut event_cycles=cycle_profile.then(||vec![vec![Vec::<u64>::new();8];count]);
   let profiling=std::env::var_os("ELASTICY_PROFILE").is_some();
   let mut phases=[0.0f64;4];
   let mut arb=c.read_chiplets.map(|chips|read_arbiter::Arbiter::with_credits(chips,c.nodes.iter().map(|n|n.read_client).collect(),c.read_credits)).transpose()?;
   let mut read_trace=arb.as_ref().map(|_|File::create(c.run_dir.join("read-admissions.jsonl"))).transpose()?.map(BufWriter::new);
   let mut decision_trace=arb.as_ref().map(|_|File::create(c.run_dir.join("read-grants.jsonl"))).transpose()?.map(BufWriter::new);

   let mut network=c.mesh_hop_cycles.map(|l|mesh::Mesh::new(c.links.iter().map(|e|e.route.clone()).collect(),l,c.links.iter().map(|e|e.depth.unwrap_or(c.depth)).collect())).transpose()?;
   ensure!(network.is_some()||c.links.iter().all(|e|e.route.is_empty()),"mesh routes require mesh_hop_cycles");
   let skip_idle = c.native;
   let has_inputs: Vec<bool> = incoming.iter().map(|ins| ins.iter().any(|e| e.is_some())).collect();
   let mut ever_woke: Vec<bool> = has_inputs.iter().map(|&hi| !hi).collect();
   let mut done_streak: Vec<u8> = vec![0; count];
   for cycle in 0..c.max_cycles {
    if let Some(m)=network.as_mut(){m.advance(cycle);}
    if cycle==0 || last_progress.elapsed()>=Duration::from_secs(5) {
      progress(&c,json!({"phase":"simulation","cycles":cycle,"simulation_wall_secs":start.elapsed().as_secs_f64(),"startup_wall_secs":startup_wall_secs,"configuration_wall_secs":configuration_wall_secs,"sent":sent.iter().sum::<u64>(),"received":received.iter().sum::<u64>(),"queued":occupancy.iter().sum::<usize>()}))?;
      last_progress=Instant::now();
    }
    ensure!(c.timeout_secs==0 || start.elapsed()<Duration::from_secs(c.timeout_secs),"operator simulation wall-clock timeout after {} cycles and {:.3} seconds",cycle,start.elapsed().as_secs_f64());
    ensure!(time.tick().time()==cycle,"DAM clock advanced unexpectedly");
    // Snapshot every edge before ticking any operator. This prevents host
    // visitation order from creating a zero-cycle path or extra FIFO slots.
    let mut phase=profiling.then(Instant::now);
    let heads:Vec<_>=receivers.iter().enumerate().map(|(i,rx)|{
     if let Some(m)=network.as_ref(){if m.remote(i){return m.peek(i,cycle).cloned();}}
     match rx.peek(){PeekResult::Something(e) if e.time<=time.tick()=>Some(e.data),_=>None}
    }).collect();
    let capacity:Vec<_>=senders.iter().enumerate().map(|(i,tx)|{
     if let Some(m)=network.as_ref(){if m.remote(i){return m.can_push(i);}}
     matches!(tx.enqueue_status(time),EnqueueStatus::Ready)
    }).collect();
    if let Some(t)=phase { phases[0]+=t.elapsed().as_secs_f64();phase=Some(Instant::now()); }
    let selected=arb.as_mut().map(|a|a.select());
    let mut requests=Vec::new();
    for i in 0..count {
      let inputs:Vec<_>=incoming[i].iter().enumerate().filter_map(|(p,e)|e.and_then(|e|heads[e].clone().map(|t|(p,t)))).collect();
      if skip_idle && cycle >= c.nodes[i].hold_output_until {
        if done_streak[i] >= 4 && inputs.is_empty() {
          requests.push(Request { opcode: 4, inputs, ready: 0 });
          continue;
        }
        if !ever_woke[i] {
          if inputs.is_empty() {
            requests.push(Request { opcode: 3, inputs, ready: 0 });
            continue;
          } else {
            ever_woke[i] = true;
          }
        }
      } else if !inputs.is_empty() {
        ever_woke[i] = true;
      }
      let mut ready=(0..4).fold(0,|m,p|m|if outgoing[i][p].is_none_or(|e|capacity[e]){1<<p}else{full[i]+=1;0});
      if cycle<c.nodes[i].hold_output_until {ready=0;}
      if let Some(selected)=selected.as_ref(){ready|=1<<8;if selected[i]{ready|=1<<9;}}
      requests.push(Request { opcode:0, inputs, ready });
    }
    if let Some(t)=phase { phases[1]+=t.elapsed().as_secs_f64();phase=Some(Instant::now()); }
    let replies = backend.step(&requests, &c.nodes)?;
    if let Some(t)=phase { phases[2]+=t.elapsed().as_secs_f64();phase=Some(Instant::now()); }
    if let Some(a)=arb.as_mut(){
     let selected=selected.as_ref().unwrap();
     for (i,r) in replies.iter().enumerate(){
      if let Some(client)=a.clients[i]{
       if selected[i]{if let Some(f)=decision_trace.as_mut(){writeln!(f,"{}",json!([cycle,i,client.chiplet,client.phase]))?;}}
       a.wanted[i]=r.status&(1<<6)!=0;
       if r.status&(1<<7)!=0{ensure!(selected[i],"ungranted read at node {i}");a.issued[i]+=1;if let Some(f)=read_trace.as_mut(){writeln!(f,"{}",json!([cycle,i,client.chiplet,client.phase]))?;}}
      }else{ensure!(r.status&((1<<6)|(1<<7))==0,"memory request without chiplet/phase binding at node {i}");}
     }
    }
    let all_done=replies.iter().all(|r|r.status&2!=0);let mut transfers=0;
    if skip_idle {
      for (i, r) in replies.iter().enumerate() {
        if requests[i].opcode == 0 {
          if (r.status & 2) != 0 && r.accepted == 0 && r.outputs.is_empty() && (r.status & ((1<<6)|(1<<7))) == 0 {
            done_streak[i] = done_streak[i].saturating_add(1);
          } else {
            done_streak[i] = 0;
          }
        }
      }
    }
    for (i,r) in replies.iter().enumerate(){
      for p in 0..4 {if r.accepted&(1<<p)!=0{
        let e=incoming[i][p].context("accepted unconnected input")?;
        ensure!(heads[e].is_some() && occupancy[e]>0,"input underflow");
        if let Some(m)=network.as_mut().filter(|m|m.remote(e)){m.pop(e,cycle);}else{receivers[e].dequeue(time)?;}occupancy[e]-=1;received[i]+=1;transfers+=1;
         if first_recv[i]==u64::MAX{first_recv[i]=cycle;} last_recv[i]=cycle;
        if let Some(events)=event_cycles.as_mut(){events[i][p].push(cycle);}
        if let Some(trace) = &mut trace { writeln!(trace,"{}",json!({"cycle":cycle,"node":c.nodes[i].id,"port":p,"channel":c.links[e].channel,"dir":"recv"}))?; }
      }}
    }
    for (i,r) in replies.iter().enumerate(){for (p,t) in &r.outputs{
      if let Some(e)=outgoing[i][*p]{
        ensure!(capacity[e] && (network.as_ref().is_some_and(|m|m.remote(e)) || occupancy[e]<c.links[e].depth.unwrap_or(c.depth)),"output overflow");
        // DAM also imposes its minimum one-cycle send latency. Timestamp is
        // absolute, so this does not add another cycle to the requested delay.
        if let Some(m)=network.as_mut().filter(|m|m.remote(e)){m.push(e,t.clone());}else{senders[e].enqueue(time,ChannelElement::new(Time::new(cycle+c.latency),t.clone()))?;}
        occupancy[e]+=1;peaks[e]=peaks[e].max(occupancy[e]);
      }
      sent[i]+=1;transfers+=1;
      if first_send[i]==u64::MAX{first_send[i]=cycle;} last_send[i]=cycle;
      if let Some(events)=event_cycles.as_mut(){events[i][4+*p].push(cycle);}
      if let Some(trace) = &mut trace { let hex=t.0.iter().rev().map(|w|format!("{w:08x}")).collect::<String>();
      writeln!(trace,"{}",json!({"cycle":cycle,"node":c.nodes[i].id,"port":p,"dir":"send","bits":hex,"discarded":outgoing[i][*p].is_none()}))?; }
    }}
    for &(i,n) in &c.completion_sinks {ensure!(received[i]<=n,"completion sink {i} received too many tokens");}
    if layer_end.is_none()&&!c.completion_sinks.is_empty()&&c.completion_sinks.iter().all(|(i,n)|received[*i]==*n){layer_end=Some((cycle+1,start.elapsed().as_secs_f64()));}
    quiet=if all_done && transfers==0 && occupancy.iter().all(|x|*x==0){quiet+1}else{0};
    no_transfer=if transfers==0 {no_transfer+1} else {0};
    if c.no_transfer_cycles>0 && no_transfer>=c.no_transfer_cycles && !all_done {
      if let Some(f)=read_trace.as_mut(){f.flush()?;}if let Some(f)=decision_trace.as_mut(){f.flush()?;}
      // Read channel heads through the same mesh-aware snapshot used by the
      // execution loop. A timeout is diagnostic evidence, not proof that an
      // operator could never finish its internal work.
      let nodes:Vec<_>=replies.iter().enumerate().map(|(i,r)|json!({
        "index":i,"id":c.nodes[i].id,"kind":c.nodes[i].kind,"status":r.status,
        "accepted":r.accepted,"ready":requests[i].ready,
        "sent":sent[i],"received":received[i],"full_port_cycles":full[i],
        "incoming":incoming[i],"outgoing":outgoing[i]})).collect();
      fs::write(c.run_dir.join("stall-snapshot.json"),serde_json::to_vec_pretty(&json!({
        "status":"no_transfer_diagnostic_stop","cycles":cycle+1,"no_transfer_cycles":no_transfer,
        "nodes":nodes,"occupancy":occupancy,"peak_occupancy":peaks,
        "channel_heads":heads.iter().map(|t|t.as_ref().map(|t|&t.0)).collect::<Vec<_>>(),
        "reader_issued":arb.as_ref().map(|a|&a.issued)}))?)?;
      backend.finish(&c.nodes, &c.run_dir)?;
      bail!("no transfers for {} cycles; diagnostic snapshot saved",no_transfer);
    }
    if let Some(t)=phase { phases[3]+=t.elapsed().as_secs_f64(); }
    if quiet>=4 {
      let simulation_wall_secs=start.elapsed().as_secs_f64();
      if let Some(events)=event_cycles.as_ref(){
        let mut file=BufWriter::new(File::create(c.run_dir.join("profile-cycles.json"))?);
        serde_json::to_writer(&mut file,&json!({"port_order":"recv0..3,send0..3","reset_warmup_cycles":reset_warmup_cycles,"warmup_cycles":c.warmup_cycles,"cycles":cycle+1,"events":events}))?;
        file.flush()?;
      }
      if profiling {
        fs::write(c.run_dir.join("profile-coordinator.json"),json!({"snapshot_secs":phases[0],"requests_secs":phases[1],"backend_secs":phases[2],"commit_secs":phases[3],"simulation_wall_secs":simulation_wall_secs}).to_string())?;
      }
      if let Some(f)=read_trace.as_mut(){f.flush()?;}if let Some(f)=decision_trace.as_mut(){f.flush()?;}
      if let Some(a)=arb.as_ref(){fs::write(c.run_dir.join("read-arbitration.json"),serde_json::to_vec_pretty(&json!({"tiles_per_chiplet_cycle":c.read_credits,"policy":"lowest phase ID, round-robin within phase","request_pipeline_cycles":1,"clients":a.clients,"grants":a.grants,"issued":a.issued,"contested_cycles":a.contested_cycles,"idle_cycles":a.idle_cycles}))?)?;}
      backend.finish(&c.nodes, &c.run_dir)?;
      if let Some(trace) = &mut trace { trace.flush()?; }
      return Ok(json!({"status":"complete","cycles":cycle+1,"layer_end_cycles":layer_end.map(|x|x.0),"layer_end_wall_secs":layer_end.map(|x|x.1),"simulation_cc_s":(cycle+1) as f64/simulation_wall_secs,"configuration_cycles":configuration_cycles,
         "reset_warmup_cycles":reset_warmup_cycles,
         "warmup_cycles":c.warmup_cycles,"warmup_wall_secs":warmup_wall_secs,
         "simulation_wall_secs":simulation_wall_secs,"startup_wall_secs":startup_wall_secs,"configuration_wall_secs":configuration_wall_secs,
         "mesh_hop_cycles":c.mesh_hop_cycles,"mesh_admitted":network.as_ref().map(|m|&m.admitted),"mesh_peak_reserved":network.as_ref().map(|m|&m.peak_reserved),
         "depth":c.depth,"latency":c.latency,"peak_occupancy":peaks,"sent":sent,"received":received,"full_port_cycles":full,
          "first_send":first_send.iter().map(|&x|if x==u64::MAX{-1i64}else{x as i64}).collect::<Vec<_>>(),"last_send":last_send,
          "first_recv":first_recv.iter().map(|&x|if x==u64::MAX{-1i64}else{x as i64}).collect::<Vec<_>>(),"last_recv":last_recv,         "backend":if c.native {"native"} else {"process"}, "threads":if c.native {c.threads.min(count)} else {count}, "trace":c.trace,
         "hardware_only":true,"noc":false,"unrestricted_offchip_credits":c.read_chiplets.is_none(),"read_chiplets":c.read_chiplets,"read_tiles_per_chiplet_cycle":c.read_chiplets.map(|_|c.read_credits),"neighbor_borrowing":false,
         "mock_tensor_io":c.mock_tensor_io,"real_metadata_io":true}));
    }
    time.advance(Time::new(cycle+1));
   }
   // Retain evidence from bounded diagnostic runs even when hardware cannot drain.
   if let Some(events)=event_cycles.as_ref(){
     let mut file=BufWriter::new(File::create(c.run_dir.join("profile-cycles.json"))?);
     serde_json::to_writer(&mut file,&json!({"status":"incomplete","port_order":"recv0..3,send0..3","warmup_cycles":c.warmup_cycles,"cycles":c.max_cycles,"events":events}))?;
     file.flush()?;
   }
   let heads:Vec<_>=receivers.iter().map(|rx|match rx.peek(){PeekResult::Something(e)=>Some(e.data.0),_=>None}).collect();
   fs::write(c.run_dir.join("incomplete.json"),serde_json::to_string_pretty(&json!({
     "status":"incomplete","cycles":c.max_cycles,"simulation_wall_secs":start.elapsed().as_secs_f64(),
     "sent":sent,"received":received,"occupancy":occupancy,"peak_occupancy":peaks,
     "channel_heads":heads,"full_port_cycles":full}))?)?;
   backend.finish(&c.nodes, &c.run_dir)?;
   bail!("hardware did not complete within {} cycles; queued={}, nonempty_channels={}; see node logs",c.max_cycles,occupancy.iter().sum::<usize>(),occupancy.iter().filter(|n| **n>0).count())
  })();
  *saved.lock().unwrap()=Some(outcome.map_err(|e|format!("{e:#}")));
 });
    program.add_child(context);
    let executed = program
        .initialize(
            InitializationOptionsBuilder::default()
                .run_flavor_inference(false)
                .build()?,
        )?
        .run(RunOptions::default());
    ensure!(executed.passed(), "DAM execution failed");
    let outcome = result
        .lock()
        .unwrap()
        .take()
        .context("missing simulation result")?;
    outcome.map_err(anyhow::Error::msg)
}
fn main() -> Result<()> {
    let path = std::env::args()
        .nth(1)
        .context("usage: elasticy-operators runtime.json")?;
    let c: Config = serde_json::from_str(&fs::read_to_string(path)?)?;
    if c.native {
        for key in [
            "DAM_MOCK_TENSOR_READS",
            "DAM_MOCK_TENSOR_WRITES",
            "DAM_MEMORY_VARIANT",
        ] {
            std::env::remove_var(key);
        }
    }
    let report = c.run_dir.join("result.json");
    let runtime_start = Instant::now();
    let result = run(c);
    let runtime_wall_secs = runtime_start.elapsed().as_secs_f64();
    match result {
        Ok(mut r) => {
            r["runtime_wall_secs"] = json!(runtime_wall_secs);
            fs::write(&report, serde_json::to_string_pretty(&r)?)?;
            println!("{}", r);
            Ok(())
        }
        Err(e) => {
            fs::write(
                &report,
                serde_json::to_string_pretty(
                    &json!({"status":"failed","error":format!("{e:#}"),"runtime_wall_secs":runtime_wall_secs}),
                )?,
            )?;
            Err(e)
        }
    }
}
