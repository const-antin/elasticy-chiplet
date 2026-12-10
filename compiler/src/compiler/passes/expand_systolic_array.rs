use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{MatmulT, Node, SystolicArray};

/// Expands each abstract [`SystolicArray`] node into an explicit n×n grid of [`MatmulT`] PE nodes
/// with the same channel wiring as [`crate::compiler::passes::hop_lower`]'s `visit_systolic_array`.
///
/// Run this before packing and BSV codegen so that `collect_mmu_cfg_for_group` sees `MatmulT`
/// nodes (which it already handles) rather than the opaque `SystolicArray`.
pub struct ExpandSystolicArrayPass;

impl ExpandSystolicArrayPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut out: Vec<Box<dyn Node>> = Vec::with_capacity(nodes.len());
        for node in nodes {
            if let Some(sa) = node.as_any().downcast_ref::<SystolicArray>() {
                out.extend(expand(sa));
            } else {
                out.push(node);
            }
        }
        out
    }
}

fn expand(sa: &SystolicArray) -> Vec<Box<dyn Node>> {
    let p = sa.n;
    assert_eq!(sa.a_inputs.len(), p);
    assert_eq!(sa.w_inputs.len(), p);
    assert_eq!(sa.c_outputs.len(), p);

    // Intermediate channels — mirrors hop_lower::visit_systolic_array topology:
    //   A flows bottom→top (enters at row p-1, exits at row 0)
    //   W flows top→bottom (enters at row 0, exits at row p-1)
    //   psum accumulates left→right within each row; rightmost output = sa.c_outputs[row]
    let mut a_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
    let mut b_out_ch: Vec<Vec<Option<ChannelID>>> = vec![vec![None; p]; p];
    let mut psum_out_ch: Vec<Vec<ChannelID>> = vec![vec![ChannelID::new(); p]; p];

    for m in 0..p {
        for n in 0..p {
            if m > 0     { a_out_ch[m][n] = Some(ChannelID::new()); }
            if m < p - 1 { b_out_ch[m][n] = Some(ChannelID::new()); }
            if n < p - 1 { psum_out_ch[m][n] = ChannelID::new(); }
            else         { psum_out_ch[m][n] = sa.c_outputs[m]; }
        }
    }

    let mut pes: Vec<Box<dyn Node>> = Vec::with_capacity(p * p);
    for m in 0..p {
        for n in 0..p {
            let a_in     = if m == p - 1 { sa.a_inputs[n] } else { a_out_ch[m + 1][n].unwrap() };
            let a_out    = a_out_ch[m][n];
            let w_in     = if m == 0     { sa.w_inputs[n] } else { b_out_ch[m - 1][n].unwrap() };
            let w_out    = b_out_ch[m][n];
            let psum_in  = if n == 0     { None }           else { Some(psum_out_ch[m][n - 1]) };
            let psum_out = psum_out_ch[m][n];
            let bottom_right = m == p - 1 && n == p - 1;

            let mut pe: Box<dyn Node> = match sa.tile_size.clone() {
                Some(ts) => Box::new(MatmulT::new_with_tile_size(
                    a_in, a_out, psum_in, psum_out, w_in, w_out,
                    m, p, bottom_right, ts,
                )),
                None => Box::new(MatmulT::new(
                    a_in, a_out, psum_in, psum_out, w_in, w_out,
                    m, p, bottom_right,
                )),
            };
            // Carry the SystolicArray's phase/placement metadata onto each PE.
            // `MatmulT::new` starts with default meta (context = None); without
            // this, the expanded tiles belong to no phase context, so phased PnR
            // never marks them native to a phase and leaves them unplaced —
            // surfacing as `placement: tagged Invalid` in PackedConfigs.bsv.
            {
                let pe_meta = pe.get_meta_mut();
                pe_meta.context = sa.get_meta().context;
                pe_meta.chiplet_placement = sa.get_meta().chiplet_placement;
                pe_meta.placement_group = sa.get_meta().placement_group;
            }
            pes.push(pe);
        }
    }
    pes
}
