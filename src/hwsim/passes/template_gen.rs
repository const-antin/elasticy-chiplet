// generate_templates.rs
// Runs FIRST (only when templates change).
// Emits:   ./<name>/templates/Reconfigurable_<T>.bsv   (one per template)
//          ./<name>/templates/Reconfigurable_Any.bsv

use std::fs;
use std::path::{Path, PathBuf};
use std::collections::HashSet;

use crate::hwsim::passes::nodetype::NodeType;

// ---------------- STAGE/UNIT SHAPING HELPERS (for template packages) ----------------

#[derive(Clone, Copy)]
enum SK { CU, MU, IO, MMU, PMU }

#[derive(Clone)]
struct Stage { name: String, field: String, kind: SK, must_valid: bool }

fn build_stages(node_types: &[NodeType]) -> Vec<Stage> {
    let (mut cu, mut mu, mut io, mut mmu, mut pmu) = (1,1,1,1,1);
    let mut v = Vec::new();
    for nt in node_types {
        match nt {
            NodeType::PMU => {
                let n = format!("pmu{}", pmu); pmu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::PMU, must_valid:false });
            }
            NodeType::ElementWise => {
                let n = format!("cu{}", cu); cu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::CU, must_valid:false });
            }
            NodeType::Matmul => {
                let n = format!("mmu{}", mmu); mmu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::MMU, must_valid:false });
            }
            NodeType::Meta => {
                let n = format!("mu{}", mu); mu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::MU, must_valid:false });
            }
            NodeType::IO => {
                let n = format!("io{}", io); io += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::IO, must_valid:false });
            }
        }
    }
    if let Some(first) = v.first_mut() { first.must_valid = true; } // stage 0 must be used
    v
}

fn emit_unit_module_for_template(template: &str, node_types: &[NodeType]) -> (String, u32) {
    let t = template.replace('-', "_");
    let stages = build_stages(node_types);
    let nst = stages.len().max(1);

    let io_stage_total = stages.iter().filter(|s| matches!(s.kind, SK::IO)).count() as u32;

    let has_pmu = stages.iter().any(|st| matches!(st.kind, SK::PMU));
    let extra_params_sig = if has_pmu { "#(Int#(32) x, Int#(32) y)" } else { "" };
    let extra_params_inst = if has_pmu { ", x, y" } else { "" };

    // instantiate stage modules: inputs = stage_in[s]; outputs = stage_out[s]
    let stage_insts = stages.iter().enumerate().map(|(s, st)| {
        let call = match st.kind {
            SK::CU => "mkReconfigurableComputeUnit",
            SK::MU => "mkReconfigurableMetaUnit",
            SK::IO => "mkReconfigurableIOUnit",
            SK::MMU => "mkReconfigurableMatmulUnit",
            SK::PMU => "mkReconfigurableMemoryUnit",
        };
        let id = s;
        let cu_input = if s == 0 {
            format!("map(input_fifof, recv_commit_to_fifof)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, internal_fifos[{sq}])", sq=s-1)
        };

        let cu_output = if s == stages.len() - 1 {
            format!("map(outputUnitToFIFOF, output_units)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, internal_fifos[{s}])", s=s)
        };

        format!("    let {n} <- {call}({cu_input}, {cu_output}, {id}{extra});",
            n=st.name, call=call, id=id, extra=if matches!(st.kind, SK::PMU) { extra_params_inst } else { "".into() })
    }).collect::<Vec<_>>().join("\n");

    let active_concat = stages.iter().map(|st| format!("{}.active", st.name)).collect::<Vec<_>>().join(" && ");

    // configure lines (apply cfg/state to each stage)
    let cfg_apply = stages.iter().map(|st|
        format!("state.{f} <- {n}.configure(tuple2(tpl_1(new_state).{f}, tpl_2(new_state).{f}));", f=&st.field, n=&st.name)
    ).collect::<Vec<_>>().join("\n        ");

    let module_src = format!(r#"
typedef {NST} NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface Reconfigurable{t};
    method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool)) reconfigure(Reconfigurable{t}_Snapshot new_state);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) sends;
    method NodeState get_activity();

    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) topreempt;
    interface Vector#(NUM_PORTS, SendCommit#(GlobalPortID)) preempt_request;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) frompreempt;
    interface Vector#(NUM_PORTS, SendCommit#(StreamID)) unblock_token_out;
endinterface 

(* synthesize *)
module mkReconfigurable{t}{extra_sig}(Reconfigurable{t});

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) recv_commit_to_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommitChannelMessage);

    Reg#(NodeState) activity <- mkReg(Idle);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(GlobalPortID)) preempt_request_fifof <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frompreempt_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) topreempt_fifof <- replicateM(mkFIFOFToSendCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, InputAdapter_IFC) input_adapters = newVector;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        input_adapters[i] <- mkInputAdapter(
            frominterconnect_fifof[i].fifof,
            preempt_request_fifof[i].fifof,
            frompreempt_fifof[i].fifof,
            topreempt_fifof[i].fifof,
            unblock_token_out_fifof[i].fifof,
            fromInteger(i),
            "InputAdapter"
        );
    end

    Vector#(NUM_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    function FIFOF#(ChannelMessage) output_fifof(FIFOFToSendCommit#(ChannelMessage) x) = x.fifof;
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, map(output_fifof, fifof_to_send_commit));

    function FIFOF#(ChannelMessage) input_fifof(RecvCommitToFIFOF#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    // Stages (always instantiated)
    {stage_insts}

    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = {active_concat};
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, map(output_fifof, fifof_to_send_commit));
    Bool blocked = pack(full_units) > 0;
    Wire#(Bool) blocked_wire <- mkDWire(False);

    (* no_implicit_conditions *)
    rule get_blocked;
        blocked_wire <= blocked;
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        activity <= blocked_wire ? Blocked : active ? Active : Idle;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(t) get_send(FIFOFToSendCommit#(t) x) = x.send;

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool)) reconfigure(Reconfigurable{t}_Snapshot new_state);
        Reconfigurable{t}_State state = unpack(0);

        // configure stages (state + cfg)
        {cfg_apply}

        // snapshot main inter-stage banks (pipe)
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_STAGES)); i = i + 1) begin
            for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
                state.fifo_state[i][j] <- internal_fifos[i][j].get_reconfigure(tpl_2(new_state).fifo_state[i][j]);
            end 
        end 
        let sid = tpl_1(new_state).id;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            input_adapters[i].configure(tuple2(sid, tpl_2(new_state).input_counters[i]));
            state.input_counters[i] = input_adapters[i].get_ctr();
        end
        let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
        state.output_counters = map(tpl_1, out_counters);
        return tuple2(state, blocked);
    endmethod 
    
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, fifof_to_send_commit);
    interface topreempt = map(get_send, topreempt_fifof);
    interface preempt_request = map(get_send, preempt_request_fifof);
    interface frompreempt = map(get_recv, frompreempt_fifof);
    interface unblock_token_out = map(get_send, unblock_token_out_fifof);

    method NodeState get_activity() = activity;
endmodule
"#,
        t=t, NST=nst,
        stage_insts=stage_insts,
        active_concat=active_concat,
        cfg_apply=cfg_apply, 
        extra_sig = extra_params_sig);

    (module_src, io_stage_total)
}

// ---------------- TYPEDEFS FOR TEMPLATE PACKAGES ----------------

fn emit_typedef_for_template(template_name: &str, node_types: &[NodeType]) -> String {
    let mut config_fields = Vec::new(); let mut state_fields = Vec::new();
    let (mut cu_counter, mut mu_counter, mut io_counter, mut pmu_counter, mut mmu_counter) = (1,1,1,1,1);
    for nt in node_types {
        let (name, cfg, st) = match nt {
            NodeType::ElementWise => {
                let n=format!("cu{}", cu_counter); cu_counter+=1;
                (n, "Maybe#(ReconfigurableComputeUnitConfig)", "Maybe#(ReconfigurableComputeUnitState)")
            } 
            NodeType::PMU => {
                let n=format!("pmu{}", pmu_counter); pmu_counter+=1;
                (n, "Maybe#(ReconfigurableMemoryUnitConfig)", "Maybe#(ReconfigurableMemoryUnitState)")
            } 
            NodeType::Matmul => {
                let n=format!("mmu{}", mmu_counter); mmu_counter+=1;
                (n, "Maybe#(ReconfigurableMatmulUnitConfig)", "Maybe#(ReconfigurableMatmulUnitState)")
            } 
            NodeType::Meta => {
                let n=format!("mu{}", mu_counter); mu_counter+=1;
                (n, "Maybe#(ReconfigurableMetaUnitConfig)", "Maybe#(ReconfigurableMetaUnitState)")
            } 
            NodeType::IO => {
                let n=format!("io{}", io_counter); io_counter+=1;
                (n, "Maybe#(ReconfigurableIOUnitConfig)", "Maybe#(ReconfigurableIOUnitState)")
            }
        };
        config_fields.push(format!("    {} {};", cfg, name));
        state_fields.push(format!("    {} {};", st, name));
    }
    config_fields.push("    StreamID id;\n    Bool ready;".into());
    config_fields.push("    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;".into());
    state_fields.push("    Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;".into());
    state_fields.push("    Vector#(NUM_PORTS, MessageCtr) input_counters;".into());
    state_fields.push("    Vector#(NUM_PORTS, MessageCtr) output_counters;".into());

    format!(
        "// Configuration for {T}
typedef struct {{
{cfgs}
}} Reconfigurable{T}_Config deriving (Bits, FShow);

typedef struct {{
{sts}
}} Reconfigurable{T}_State deriving (Bits, FShow);

typedef Tuple2#(Reconfigurable{T}_Config, Reconfigurable{T}_State) Reconfigurable{T}_Snapshot;

instance HasStreamID#(Reconfigurable{T}_Config);
    function StreamID getStreamID(Reconfigurable{T}_Config x) = x.id;
endinstance",
        T = template_name.replace('-', "_"),
        cfgs = config_fields.join("\n"),
        sts = state_fields.join("\n"),
    )
}

// ---------------- TEMPLATE PACKAGE EMITTER ----------------

fn emit_package_for_template(template: &str, nts: &[NodeType]) -> String {
    let t = template.replace('-', "_");
    let typedefs = emit_typedef_for_template(template, nts);
    let (unit_src, _confirmed) = emit_unit_module_for_template(template, nts);
    
    // Generate empty fields for helper functions
    let stages = build_stages(nts);
    let empty_config_fields: Vec<String> = stages.iter().map(|st| {
        format!("        {}: tagged Invalid,", st.field)
    }).collect();
    let empty_state_fields: Vec<String> = stages.iter().map(|st| {
        format!("        {}: tagged Invalid,", st.field)
    }).collect();
    
    format!(
"package Reconfigurable_{T};

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import ReconfigurationFIFO::*; import Configs::*; import OutputUnit::*;
import FIFOF::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InputAdapter::*;

{typedefs}

function Reconfigurable{T}_Config createEmptyReconfigurable{T}_Config(StreamID id);
    return Reconfigurable{T}_Config {{
{empty_config_fields}
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    }};
endfunction 

function Reconfigurable{T}_State createEmptyReconfigurable{T}_State();
    return Reconfigurable{T}_State {{
{empty_state_fields}
        fifo_state: replicate(replicate(tagged Invalid)),
        input_counters: replicate(0),
        output_counters: replicate(0)
    }};
endfunction 

{unit}
endpackage
", T=t, typedefs=typedefs, unit=unit_src, 
        empty_config_fields=empty_config_fields.join("\n"),
        empty_state_fields=empty_state_fields.join("\n"))
}

// ---------------- ANY-UNION EMITTER (lives with templates) ----------------

fn bsv_ident_from_template(t: &str) -> String {
    let mut s = t.replace('-', "_");
    if s.is_empty() || !s.chars().next().unwrap().is_ascii_alphabetic() { s.insert(0, 'T'); }
    s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect()
}
fn typename_from_template(t: &str) -> String { format!("Reconfigurable{}_Config", bsv_ident_from_template(t)) }
fn tag_from_template(t: &str) -> String { format!("Tag_{}", bsv_ident_from_template(t)) }

fn emit_any_union(to_import: &[String]) -> String {
    let mut any = String::new();
    any.push_str("package Reconfigurable_Any;\n");
    for t in to_import { any.push_str(&format!("import Reconfigurable_{}::*;\n", t)); }
    any.push_str("\ntypedef union tagged {\n");
    for t in to_import {
        let ty  = typename_from_template(t);
        let tag = tag_from_template(t);
        any.push_str(&format!("  {} {};\n", ty, tag));
    }
    any.push_str("} AnyReconfigurableConfig deriving (Bits, FShow);\nendpackage\n");
    any
}

// ---------------- PUBLIC PASS ----------------

pub struct GenerateTemplatesPass {
    out_dir: PathBuf, // <name>/templates
}

impl GenerateTemplatesPass {
    pub fn new(name: &str) -> Self {
        let p = Path::new(name).join("examples/templates");
        std::fs::create_dir_all(&p).unwrap();
        Self { out_dir: p }
    }

    /// Run once when templates change. Returns Vec of generated template idents (for debugging).
    pub fn run(&self, groups: &[(String, Vec<usize>, Vec<NodeType>)]) -> Vec<String> {
        let mut uniq = HashSet::new();
        let mut to_import = Vec::new();
        for (gname, _ids, nts) in groups {
            if uniq.insert(gname.clone()) {
                let pkg_src = emit_package_for_template(gname, nts);
                let fname = self.out_dir.join(format!("Reconfigurable_{}.bsv", gname.replace('-', "_")));
                std::fs::write(fname, pkg_src).unwrap();
                to_import.push(gname.replace('-', "_"));
            }
        }
        // Any
        let any_src = emit_any_union(&to_import);
        std::fs::write(self.out_dir.join("Reconfigurable_Any.bsv"), any_src).unwrap();
        to_import
    }

    fn current_template_idents(&self) -> HashSet<String> {
        let mut set = HashSet::new();
        if let Ok(entries) = fs::read_dir(&self.out_dir) {
            for e in entries.flatten() {
                let p = e.path();
                if let Some(fname) = p.file_name().and_then(|s| s.to_str()) {
                    // Match Reconfigurable_<IDENT>.bsv and extract <IDENT>
                    if let Some(stem) = fname.strip_prefix("Reconfigurable_").and_then(|s| s.strip_suffix(".bsv")) {
                        if stem != "Any" { set.insert(stem.to_string()); }
                    }
                }
            }
        }
        set
    }

    /// Compute desired template idents from packed groups (group names already match template names)
    fn desired_template_idents_from_groups(
        &self,
        groups: &[(String, Vec<usize>, Vec<NodeType>)]
    ) -> HashSet<String> {
        groups.iter()
            .map(|(name, _, _)| name.replace('-', "_"))
            .collect()
    }

    /// Conditionally regenerate templates only if the set of templates differs.
    /// Returns true if (re)generated, false if skipped.
    pub fn run_if_changed_from_groups(
        &self,
        groups: &[(String, Vec<usize>, Vec<NodeType>)]
    ) -> bool {
        let want = self.desired_template_idents_from_groups(groups);
        let have = self.current_template_idents();

        if want == have && !have.is_empty() {
            println!("--------------------------------------------------\n✅ Templates unchanged; reusing existing files in {}/\n--------------------------------------------------", self.out_dir.display());
            return false;
        }

        println!("🔁 TEMPLATE SET CHANGED:");
        println!("   Previous: {:?}", have);
        println!("   New     : {:?}", want);
        // Re-emit exactly the templates referenced by `groups`
        self.run(groups);
        println!("✅ Rebuilt templates and Reconfigurable_Any.bsv in {}/", self.out_dir.display());
        true
    }
}
