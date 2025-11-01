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

    // detect if any PMU stage exists -> we need extra Int#(32) x,y params
    let has_pmu = stages.iter().any(|st| matches!(st.kind, SK::PMU));
    let extra_params_sig = if has_pmu { ",\n  Int#(32) x,\n  Int#(32) y" } else { "" };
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
            format!("map(inputAdapterToFIFOF, inputs)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, pipe[{sq}])", sq=s-1)
        };

        let cu_output = if s == stages.len() - 1 {
            format!("map(outputUnitToFIFOF, output_units)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, pipe[{s}])", s=s)
        };

        format!("let {n} <- {call}({cu_input}, {cu_output}, {id}{extra});",
            n=st.name, call=call, id=id,
            extra=if matches!(st.kind, SK::PMU) { extra_params_inst } else { "".into() })
    }).collect::<Vec<_>>().join("\n  ");

    let active_concat = stages.iter().map(|st| format!("{}.active", st.name)).collect::<Vec<_>>().join(" && ");

    // configure lines (apply cfg/state to each stage)
    let cfg_apply = stages.iter().map(|st|
        format!("st.{f} <- {n}.configure(tuple2(tpl_1(ns).{f}, tpl_2(ns).{f}));", f=&st.field, n=&st.name)
    ).collect::<Vec<_>>().join("\n    ");

    let module_src = format!(r#"
typedef {NST} NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface {t}_IFC;
  method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool))
    reconfigure(Tuple2#(Reconfigurable{t}_Config, Reconfigurable{t}_State) ns);
endinterface

module mk{t}#(
  Vector#(NUM_PORTS,  InputAdapter_IFC) inputs,
  Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs{extra_sig}, 
  Wire#(NodeState) activity
) ({t}_IFC);

  Wire#(StreamID) set_new_state <- mkWire;

  // Banks between stages (edge outputs)
  Vector#(NUM_PIPE, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage)))
    pipe <- replicateM(replicateM(mkReconfigurationFIFO));
  Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, outputs);

  function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
  function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
  function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

  // Stages (always instantiated)
  {stage_insts}

  function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
  function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
  function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

  function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

  let active = {active_concat}; // cu1.active && mu2.active && ...
  Vector#(NUM_PORTS, Bool) full_units = map(isFull, outputs);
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

  method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool)) reconfigure(Reconfigurable{t}_Snapshot ns);
    Reconfigurable{t}_State st = unpack(0);

    // configure stages (state + cfg)
    {cfg_apply}

    // snapshot main inter-stage banks (pipe)
    for (Integer i = 0; i < valueOf(NUM_PIPE); i = i + 1)
      for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1)
        st.fifo_state[i][j] <- pipe[i][j].get_reconfigure(tpl_2(ns).fifo_state[i][j]);

    let in_counters <- mapM(configure_input(tpl_1(ns).id), zip(tpl_2(ns).input_counters, inputs));
    let out_counters <- mapM(configure_output(tpl_1(ns).id), zip3(tpl_2(ns).output_counters, tpl_1(ns).targets, output_units));
    st.input_counters = in_counters;
    st.output_counters = map(tpl_1, out_counters);
    return tuple2(st, blocked);
  endmethod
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

typedef Tuple2#(Reconfigurable{T}_Config, Reconfigurable{T}_State) Reconfigurable{T}_Snapshot;",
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
    format!(
"package Reconfigurable_{T};

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import InputAdapter::*; import ReconfigurationFIFO::*; import Configs::*; import OutputUnit::*;
import FIFO::*; import FIFOF::*; import GetPut::*;

{typedefs}
{unit}
endpackage
", T=t, typedefs=typedefs, unit=unit_src)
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
