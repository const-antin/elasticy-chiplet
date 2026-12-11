//! Persistent, bounded workers. A model is constructed, stepped and destroyed
//! on the same thread. DAM channels are touched only by the coordinator.
use super::{Config, Node, Reply, Request, Token};
use anyhow::{ensure, Context, Result};
use std::{
    collections::HashMap,
    ffi::{c_char, c_int, c_void, CStr, CString},
    fs::File,
    os::unix::ffi::OsStrExt,
    path::Path,
    sync::{mpsc, Arc, Mutex},
    thread::JoinHandle,
    time::Instant,
};

#[repr(C)]
struct Frame {
    opcode: u32,
    input_mask: u32,
    ready: u32,
    accepted: u32,
    output_mask: u32,
    status: u32,
    cycle: u64,
    inputs: [[u32; 64]; 4],
    outputs: [[u32; 64]; 4],
}
impl Frame {
    fn new(request: &Request) -> Self {
        let mut f = Self {
            opcode: request.opcode,
            input_mask: 0,
            ready: request.ready,
            accepted: 0,
            output_mask: 0,
            status: 0,
            cycle: 0,
            inputs: [[0; 64]; 4],
            outputs: [[0; 64]; 4],
        };
        for (port, token) in &request.inputs {
            f.input_mask |= 1 << port;
            f.inputs[*port].copy_from_slice(&token.0);
        }
        f
    }
}
unsafe extern "C" {
    fn dlopen(path: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlclose(handle: *mut c_void) -> c_int;
    fn dlerror() -> *const c_char;
}
type Create = unsafe extern "C" fn(*const u32, *const c_char, *const c_char, u32) -> *mut c_void;
type Step = unsafe extern "C" fn(*mut c_void, *mut Frame) -> c_int;
type Error = unsafe extern "C" fn(*mut c_void) -> *const c_char;
type Destroy = unsafe extern "C" fn(*mut c_void);
struct Library {
    handle: *mut c_void,
    create: Create,
    step: Step,
    error: Error,
    destroy: Destroy,
}
// Libraries contain immutable function pointers. Mutable model state never
// crosses threads; private kernel globals are either immutable or thread-local.
unsafe impl Send for Library {}
unsafe impl Sync for Library {}
impl Drop for Library {
    fn drop(&mut self) {
        unsafe {
            dlclose(self.handle);
        }
    }
}
impl Library {
    fn load(path: &Path) -> Result<Self> {
        let name = CString::new(path.as_os_str().as_bytes())?;
        #[cfg(target_os = "macos")]
        let local = 4;
        #[cfg(not(target_os = "macos"))]
        let local = 0;
        unsafe {
            let handle = dlopen(name.as_ptr(), 2 | local);
            ensure!(
                !handle.is_null(),
                "loading {}: {}",
                path.display(),
                CStr::from_ptr(dlerror()).to_string_lossy()
            );
            let symbol = |name: &CStr| -> Result<*mut c_void> {
                let p = dlsym(handle, name.as_ptr());
                ensure!(!p.is_null(), "missing native symbol {name:?}");
                Ok(p)
            };
            let result = (|| -> Result<Self> {
                let abi: unsafe extern "C" fn() -> u32 =
                    std::mem::transmute(symbol(c"native_abi")?);
                ensure!(abi() == 3, "unsupported native ABI");
                Ok(Self {
                    handle,
                    create: std::mem::transmute::<*mut c_void, Create>(symbol(c"native_create")?),
                    step: std::mem::transmute::<*mut c_void, Step>(symbol(c"native_step")?),
                    error: std::mem::transmute::<*mut c_void, Error>(symbol(c"native_error")?),
                    destroy: std::mem::transmute::<*mut c_void, Destroy>(symbol(
                        c"native_destroy",
                    )?),
                })
            })();
            if result.is_err() {
                dlclose(handle);
            }
            result
        }
    }
}
struct Instance {
    handle: *mut c_void,
    library: Arc<Library>,
    id: usize,
}
impl Instance {
    fn error(&self) -> String {
        unsafe {
            CStr::from_ptr((self.library.error)(self.handle))
                .to_string_lossy()
                .into_owned()
        }
    }
}
impl Drop for Instance {
    fn drop(&mut self) {
        unsafe {
            (self.library.destroy)(self.handle);
        }
    }
}
type Response = std::result::Result<Vec<(usize, Frame)>, String>;
struct Shard {
    send: mpsc::Sender<Option<Vec<(usize, Frame)>>>,
    recv: Mutex<mpsc::Receiver<Response>>,
    thread: Option<JoinHandle<()>>,
}
pub(super) struct Pool {
    shards: Vec<Shard>,
    // Keep DSOs loaded through thread-local destructor execution at join.
    _libraries: Vec<Arc<Library>>,
    count: usize,
    node_cycles: Vec<u64>,
    profile: bool,
    profile_path: std::path::PathBuf,
    // Coordinator wall time: packing, dispatch, receive waits, reply conversion.
    // Worker batch times overlap each other and these coordinator measurements.
    timings: [f64; 4],
    profile_steps: u64,
}
impl Drop for Pool {
    fn drop(&mut self) {
        if self.profile {
            let report = serde_json::json!({"simulation_steps":self.profile_steps,
                "pack_secs":self.timings[0],"dispatch_secs":self.timings[1],
                "receive_wait_secs":self.timings[2],"unpack_secs":self.timings[3]});
            if let Err(e) = std::fs::write(&self.profile_path, report.to_string()) {
                eprintln!("writing native profile: {e}");
            }
        }
        for shard in &self.shards {
            let _ = shard.send.send(None);
        }
        for shard in &mut self.shards {
            if let Some(thread) = shard.thread.take() {
                let _ = thread.join();
            }
        }
    }
}
impl Pool {
    pub fn new(c: &Config) -> Result<Self> {
        ensure!(c.threads > 0, "native thread count must be positive");
        // Loading is serialized, before any model instances are constructed.
        let mut libraries = HashMap::new();
        for n in &c.nodes {
            if !libraries.contains_key(&n.model) {
                libraries.insert(n.model.clone(), Arc::new(Library::load(&n.model)?));
            }
        }
        let jobs = c.threads.min(c.nodes.len());
        let mut assignments: Vec<Vec<(usize, Node, Arc<Library>)>> =
            (0..jobs).map(|_| Vec::new()).collect();
        for (i, n) in c.nodes.iter().enumerate() {
            assignments[i % jobs].push((i, n.clone(), libraries[&n.model].clone()));
        }
        let mut pool = Self {
            shards: Vec::new(),
            _libraries: libraries.values().cloned().collect(),
            count: c.nodes.len(),
            node_cycles: vec![0; c.nodes.len()],
            profile: std::env::var_os("ELASTICY_PROFILE").is_some(),
            profile_path: c.run_dir.join("profile-pool.json"),
            timings: [0.0; 4],
            profile_steps: 0,
        };
        for (index, nodes) in assignments.into_iter().enumerate() {
            let (send, requests) = mpsc::channel::<Option<Vec<(usize, Frame)>>>();
            let (replies, recv) = mpsc::channel::<Response>();
            let directory = c.run_dir.clone();
            let mock_tensor_io = c.mock_tensor_io;
            let profile = pool.profile;
            let thread = std::thread::Builder::new()
                .name(format!("bluesim-{index}"))
                .stack_size(8 * 1024 * 1024)
                .spawn(move || {
                    let instances = (|| -> Result<Vec<Instance>> {
                        nodes
                            .into_iter()
                            .map(|(i, node, library)| {
                                ensure!(node.config.len() == 512, "configuration envelope width");
                                let log = directory.join(format!("node-{i}-{}.log", node.kind));
                                File::create(&log)?;
                                let path = CString::new(log.as_os_str().as_bytes())?;
                                let file = CString::new(node.file_path)?;
                                let handle = unsafe {
                                    (library.create)(
                                        node.config.as_ptr(),
                                        path.as_ptr(),
                                        file.as_ptr(),
                                        u32::from(mock_tensor_io && !node.metadata_io),
                                    )
                                };
                                ensure!(!handle.is_null(), "native allocation failed");
                                let instance = Instance {
                                    handle,
                                    library,
                                    id: i,
                                };
                                ensure!(
                                    instance.error().is_empty(),
                                    "node {i}: {}",
                                    instance.error()
                                );
                                Ok(instance)
                            })
                            .collect()
                    })();
                    let instances = match instances {
                        Ok(instances) => {
                            let _ = replies.send(Ok(Vec::new()));
                            instances
                        }
                        Err(error) => {
                            let _ = replies.send(Err(format!("{error:#}")));
                            return;
                        }
                    };
                    let mut batch_secs = 0.0;
                    let mut batch_max_secs: f64 = 0.0;
                    let mut batch_count = 0u64;
                    while let Ok(Some(mut frames)) = requests.recv() {
                        let timer = (profile && frames.first().is_some_and(|(_, f)|f.opcode == 0)).then(Instant::now);
                        let response = (|| -> Result<()> {
                            for (local_idx, frame) in &mut frames {
                                let instance = &instances[*local_idx];
                                let status =
                                    unsafe { (instance.library.step)(instance.handle, frame) };
                                ensure!(status == 0, "node {}: {}", instance.id, instance.error());
                            }
                            Ok(())
                        })();
                        if let Some(timer) = timer {
                            let elapsed = timer.elapsed().as_secs_f64();
                            batch_secs += elapsed;
                            batch_max_secs = batch_max_secs.max(elapsed);
                            batch_count += 1;
                        }
                        let failed = response.is_err();
                        if replies
                            .send(response.map(|_| frames).map_err(|e| format!("{e:#}")))
                            .is_err()
                            || failed
                        {
                            break;
                        }
                    }
                    if profile {
                        let report = serde_json::json!({"worker":index,"models":instances.len(),
                            "batches":batch_count,"model_batch_wall_secs":batch_secs,"max_batch_wall_secs":batch_max_secs});
                        if let Err(e) = std::fs::write(directory.join(format!("profile-worker-{index}.json")), report.to_string()) {
                            eprintln!("writing worker profile: {e}");
                        }
                    }
                    // Drop all models on their owning thread, then the libraries.
                })?;
            pool.shards.push(Shard {
                send,
                recv: Mutex::new(recv),
                thread: Some(thread),
            });
        }
        for shard in &pool.shards {
            shard
                .recv
                .lock()
                .unwrap()
                .recv()
                .context("native initialization worker exited")?
                .map_err(anyhow::Error::msg)?;
        }
        Ok(pool)
    }
    pub fn step(&mut self, requests: &[Request]) -> Result<Vec<Reply>> {
        ensure!(
            requests.len() == self.count,
            "native request count mismatch"
        );
        let profiling = self.profile && requests.first().is_some_and(|r| r.opcode == 0);
        let mut timer = profiling.then(Instant::now);
        if profiling {
            self.profile_steps += 1;
        }
        let n_shards = self.shards.len();
        let mut batches: Vec<Vec<(usize, Frame)>> =
            (0..n_shards).map(|_| Vec::new()).collect();
        let mut replies: Vec<Option<Reply>> = (0..self.count).map(|_| None).collect();
        for (i, request) in requests.iter().enumerate() {
            if request.opcode == 3 {
                replies[i] = Some(Reply { accepted: 0, outputs: Vec::new(), status: 0 });
                continue;
            }
            if request.opcode == 4 {
                replies[i] = Some(Reply { accepted: 0, outputs: Vec::new(), status: 2 });
                continue;
            }
            batches[i % n_shards].push((i / n_shards, Frame::new(request)));
        }
        if let Some(t) = timer {
            self.timings[0] += t.elapsed().as_secs_f64();
            timer = Some(Instant::now());
        }
        let mut active_shards = vec![false; n_shards];
        for (s, (shard, batch)) in self.shards.iter().zip(batches).enumerate() {
            if !batch.is_empty() {
                active_shards[s] = true;
                shard.send.send(Some(batch))?;
            }
        }
        if let Some(t) = timer {
            self.timings[1] += t.elapsed().as_secs_f64();
        }
        for (s, shard) in self.shards.iter().enumerate() {
            if !active_shards[s] {
                continue;
            }
            let timer = profiling.then(Instant::now);
            let frames = shard
                .recv
                .lock()
                .unwrap()
                .recv()
                .context("native worker exited")?
                .map_err(anyhow::Error::msg)?;
            if let Some(t) = timer {
                self.timings[2] += t.elapsed().as_secs_f64();
            }
            let timer = profiling.then(Instant::now);
            for (local_idx, f) in frames {
                let i = local_idx * n_shards + s;
                ensure!(f.cycle == self.node_cycles[i], "native batch clock drift");
                self.node_cycles[i] += 1;
                let outputs = (0..4)
                    .filter(|p| f.output_mask & (1 << p) != 0)
                    .map(|p| (p, Token(f.outputs[p].to_vec())))
                    .collect();
                replies[i] = Some(Reply {
                    accepted: f.accepted,
                    outputs,
                    status: f.status,
                });
            }
            if let Some(t) = timer {
                self.timings[3] += t.elapsed().as_secs_f64();
            }
        }
        replies
            .into_iter()
            .map(|r| r.context("missing native reply"))
            .collect()
    }
}
