//! Checked ownership and link semantics for multiple DAM models per chiplet.
//! Simulation partitions never create extra physical memory interfaces.
use anyhow::{bail, ensure, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum LinkKind { Internal, Gateway, Package, Pmu, Memory }

impl LinkKind {
    /// Registered memory ACKs arrive after the hardware step. Keep one small
    /// elastic transport slot in addition to the latency pipeline, so a
    /// continuously ready native endpoint retains II=1 across a DAM seam.
    /// This is explicit boundary storage, not additional PMU/prefetch SRAM.
    pub fn host_channel_depth(self, latency: u32) -> usize {
        match self {
            Self::Internal | Self::Gateway | Self::Package => latency as usize,
            Self::Memory => latency as usize + 1,
            Self::Pmu => 1,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Link {
    pub source: usize,
    pub source_lane: usize,
    pub destination: usize,
    pub destination_lane: usize,
    pub kind: LinkKind,
    pub latency_cycles: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Member {
    pub chiplet: usize,
    /// Whether this model participates in the chiplet-wide credit rendezvous.
    pub credit_client: bool,
    /// Exactly one service owns Ramulator plus read admission per chiplet.
    pub memory_service: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Composition {
    pub abi: u32,
    pub chiplets: usize,
    pub members: Vec<Member>,
    pub links: Vec<Link>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LanePolicy {
    pub latency: u32,
    pub throttled: bool,
    /// Transport data/control credits guarantee admission. Other lane kinds
    /// keep the queued flit until the actual receiver acknowledges it.
    pub credit_backed: bool,
    pub host_channel_depth: usize,
}

pub struct Checked {
    pub outputs: Vec<Vec<Option<LanePolicy>>>,
    pub inputs: Vec<Vec<Option<LanePolicy>>>,
    pub credit_groups: Vec<Vec<usize>>,
}

impl Composition {
    pub fn validate(&self, lanes: &[usize], transport_lanes: &[usize],
                    mesh: &[(usize, usize, usize, usize)]) -> Result<Checked> {
        ensure!(self.abi == 1, "unsupported composed-node ABI");
        ensure!(self.chiplets > 0 && self.members.len() == lanes.len()
            && lanes.len() == transport_lanes.len(), "composition/model count mismatch");
        let mut services = vec![0; self.chiplets];
        let mut groups = vec![Vec::new(); self.chiplets];
        let mut represented = HashSet::new();
        for (i, m) in self.members.iter().enumerate() {
            ensure!(m.chiplet < self.chiplets, "unknown chiplet for model {i}");
            represented.insert(m.chiplet);
            services[m.chiplet] += usize::from(m.memory_service);
            if m.credit_client { groups[m.chiplet].push(i); }
        }
        ensure!(represented.len() == self.chiplets, "chiplet has no models");
        ensure!(services.iter().all(|&n| n == 1), "each chiplet needs exactly one memory service");
        ensure!(groups.iter().all(|g| !g.is_empty()), "chiplet has no credit clients");
        let physical: HashSet<_> = mesh.iter().copied().collect();
        ensure!(physical.len() == mesh.len(), "duplicate physical link");
        let mut described = HashSet::new();
        let mut outputs: Vec<_> = lanes.iter().map(|&n| vec![None; n]).collect();
        let mut inputs = outputs.clone();
        for link in &self.links {
            let (a, ap, b, bp) = (link.source, link.source_lane, link.destination, link.destination_lane);
            ensure!(a < lanes.len() && b < lanes.len() && a != b, "invalid link models");
            ensure!(ap < lanes[a] && bp < lanes[b], "link lane outside model descriptor");
            ensure!((1..=128).contains(&link.latency_cycles), "link latency must be 1..128");
            ensure!(described.insert((a, ap, b, bp)), "duplicate link policy");
            ensure!(outputs[a][ap].is_none() && inputs[b][bp].is_none(), "lane connected twice");
            let same = self.members[a].chiplet == self.members[b].chiplet;
            ensure!(same == (link.kind != LinkKind::Package), "only package links may cross chiplets");
            if link.kind == LinkKind::Memory {
                ensure!(self.members[a].memory_service != self.members[b].memory_service,
                    "memory link must connect one service and one client");
            }
            let credit_backed = matches!(link.kind, LinkKind::Internal | LinkKind::Gateway | LinkKind::Package);
            if matches!(link.kind, LinkKind::Internal | LinkKind::Package) {
                ensure!(ap < transport_lanes[a] && bp < transport_lanes[b],
                    "data-mesh link uses a nontransport lane");
            }
            if matches!(link.kind, LinkKind::Pmu | LinkKind::Memory) {
                ensure!(ap >= transport_lanes[a] && bp >= transport_lanes[b],
                    "memory/PMU link aliases the data-mesh lanes");
            }
            let policy = LanePolicy { latency: link.latency_cycles,
                throttled: link.kind == LinkKind::Package, credit_backed,
                host_channel_depth: link.kind.host_channel_depth(link.latency_cycles) };
            outputs[a][ap] = Some(policy); inputs[b][bp] = Some(policy);
        }
        ensure!(physical == described, "every physical link needs exactly one matching policy");
        Ok(Checked { outputs, inputs, credit_groups: groups })
    }
}

/// Map a request to one stable chiplet-owned service. The endpoint key is
/// global within that chiplet; partition-local reader indices must not alias.
pub fn memory_routes(owners: &[(usize, usize, usize)]) -> Result<BTreeMap<(usize, usize), usize>> {
    let mut routes = BTreeMap::new();
    for &(chiplet, endpoint, worker) in owners {
        if routes.insert((chiplet, endpoint), worker).is_some() {
            bail!("duplicate memory endpoint ({chiplet},{endpoint})");
        }
    }
    Ok(routes)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture() -> (Composition, Vec<(usize, usize, usize, usize)>) {
        let members = (0..6).map(|i| Member {chiplet:i/3,credit_client:i%3<2,memory_service:i%3==2}).collect();
        let links = vec![
            Link{source:0,source_lane:0,destination:1,destination_lane:0,kind:LinkKind::Internal,latency_cycles:1},
            Link{source:1,source_lane:1,destination:3,destination_lane:1,kind:LinkKind::Package,latency_cycles:16},
            Link{source:0,source_lane:3,destination:2,destination_lane:3,kind:LinkKind::Memory,latency_cycles:1}];
        let mesh=links.iter().map(|l|(l.source,l.source_lane,l.destination,l.destination_lane)).collect();
        (Composition{abi:1,chiplets:2,members,links},mesh)
    }
    #[test]
    fn splits_have_distinct_link_timing_and_shared_chiplet_ownership() {
        let (c,m)=fixture();let p=c.validate(&[4;6],&[2;6],&m).unwrap();
        assert_eq!(p.credit_groups,vec![vec![0,1],vec![3,4]]);
        assert_eq!(p.outputs[0][0],Some(LanePolicy{latency:1,throttled:false,credit_backed:true,host_channel_depth:1}));
        assert_eq!(p.outputs[1][1],Some(LanePolicy{latency:16,throttled:true,credit_backed:true,host_channel_depth:16}));
        assert!(!p.inputs[2][3].unwrap().credit_backed);
        assert_eq!(p.inputs[2][3].unwrap().host_channel_depth,2);
        assert_eq!(LinkKind::Pmu.host_channel_depth(1),1);
    }
    #[test]
    fn invalid_ownership_or_missing_policy_fails_before_launch() {
        let (mut c,m)=fixture();c.members[1].memory_service=true;
        assert!(c.validate(&[4;6],&[2;6],&m).is_err());
        let (mut c,m)=fixture();c.links[0].kind=LinkKind::Package;
        assert!(c.validate(&[4;6],&[2;6],&m).is_err());
        let (mut c,m)=fixture();c.links.pop();
        assert!(c.validate(&[4;6],&[2;6],&m).is_err());
        let (mut c,m)=fixture();c.links[2].destination=5;
        assert!(c.validate(&[4;6],&[2;6],&m).is_err());
    }
    #[test]
    fn endpoint_ids_are_unique_within_each_chiplet() {
        assert!(memory_routes(&[(0,2,0),(0,2,1)]).is_err());
        assert_eq!(memory_routes(&[(0,2,0),(1,2,1)]).unwrap().len(),2);
    }
}
