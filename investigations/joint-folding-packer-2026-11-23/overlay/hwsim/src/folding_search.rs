//! Transactional search over ordered, indivisible compiler annotations.
//!
//! The backend must rebuild each window from the immutable operator graph,
//! include its real boundary buffers and already committed live hosts, and
//! validate storage, ports and per-chiplet capacity before returning Fits.
//! This module deliberately has no guessed buffer reserve or hardware sizing.
use std::ops::Range;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BoundaryPolicy {
    /// Keep boundary storage in ordinary PMUs. Interior storage may use MMUs.
    OrdinaryPmu,
    /// Allow boundary storage in MMUs, charging the host's complete lifetime.
    AllowMmuFallback,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Fold<P> {
    pub units: Range<usize>,
    pub boundary_policy: BoundaryPolicy,
    /// Owns the accepted graph, packing and lifetime/physical reservations.
    pub packing: P,
}

#[derive(Debug)]
pub enum Trial<P> {
    Fits(P),
    /// Search found no legal fit; this is not a proof of impossibility.
    NoFit(String),
}

#[derive(Debug, PartialEq, Eq)]
pub struct Attempt {
    pub units: Range<usize>,
    pub boundary_policy: BoundaryPolicy,
    pub fitted: bool,
    pub diagnostic: Option<String>,
}

#[derive(Debug)]
pub struct Plan<P> {
    pub folds: Vec<Fold<P>>,
    pub attempts: Vec<Attempt>,
}

#[derive(Debug)]
pub struct FailedPlan<P> {
    pub committed: Vec<Fold<P>>,
    pub attempts: Vec<Attempt>,
    pub units: Range<usize>,
    pub error: String,
}

/// A trial is independent of the previous uncommitted trial. It may inspect
/// accepted earlier folds but must preserve their pinned live storage.
pub trait PackingBackend {
    type Packing;
    fn try_pack(
        &mut self,
        committed: &[Fold<Self::Packing>],
        units: Range<usize>,
        policy: BoundaryPolicy,
    ) -> Result<Trial<Self::Packing>, String>;
}

/// Grow each folding window until the first failed extension. Commit exactly
/// the last successful candidate, never a recomputed approximation of it.
/// A backend error is fatal; only an explicit NoFit permits rollback/fallback.
pub fn search<B: PackingBackend>(
    unit_count: usize,
    backend: &mut B,
) -> Result<Plan<B::Packing>, FailedPlan<B::Packing>> {
    let mut folds = Vec::new();
    let mut attempts = Vec::new();
    let mut start = 0;
    while start < unit_count {
        let mut accepted = None;
        let mut failed_extension = None;
        for end in start + 1..=unit_count {
            let window = start..end;
            let mut fit = None;
            for policy in [BoundaryPolicy::OrdinaryPmu, BoundaryPolicy::AllowMmuFallback] {
                match backend.try_pack(&folds, window.clone(), policy) {
                    Ok(Trial::Fits(packing)) => {
                        attempts.push(Attempt { units: window.clone(), boundary_policy: policy,
                            fitted: true, diagnostic: None });
                        fit = Some(Fold { units: window.clone(), boundary_policy: policy, packing });
                        break;
                    }
                    Ok(Trial::NoFit(reason)) => {
                        attempts.push(Attempt { units: window.clone(), boundary_policy: policy,
                            fitted: false, diagnostic: Some(reason.clone()) });
                        failed_extension = Some(reason);
                    }
                    Err(error) => return Err(FailedPlan {
                        committed: folds, attempts, units: window, error,
                    }),
                }
            }
            match fit {
                Some(candidate) => accepted = Some(candidate),
                None => break,
            }
        }
        let Some(candidate) = accepted else {
            return Err(FailedPlan { committed: folds, attempts, units: start..start + 1,
                error: failed_extension.expect("both policies were tried") });
        };
        start = candidate.units.end;
        folds.push(candidate);
    }
    Ok(Plan { folds, attempts })
}

#[cfg(test)]
mod tests {
    use super::*;

    // A small concrete storage model, independent of the search mechanism:
    // edges crossing the window require storage, internal edges do not.
    // An accepted value pins its host until its consumer's unit executes.
    struct Fixture {
        operators: Vec<usize>,
        edges: Vec<(usize, usize)>,
        pmus: usize,
        mmus: usize,
        serial: usize,
    }
    #[derive(Debug, PartialEq, Eq)]
    struct Packed {
        serial: usize,
        boundary: Vec<(usize, usize)>,
        mmu_holds: usize,
    }
    impl PackingBackend for Fixture {
        type Packing = Packed;
        fn try_pack(&mut self, committed: &[Fold<Packed>], w: Range<usize>, policy: BoundaryPolicy)
            -> Result<Trial<Packed>, String> {
            self.serial += 1;
            let carried: Vec<_> = committed.iter().flat_map(|p| &p.packing.boundary)
                .filter(|(_, consumer)| *consumer >= w.start).copied().collect();
            let mut boundary: Vec<_> = self.edges.iter().filter(|(p,c)| w.contains(p) && *c>=w.end)
                .copied().collect();
            let operators: usize = self.operators[w.clone()].iter().sum();
            // This fixture has one unit of ordinary capacity per live buffer.
            // Carried hosts cannot be displaced by a trial's arithmetic.
            let occupied = carried.len() + boundary.len();
            let extra = occupied.saturating_sub(self.pmus);
            let legal = (extra == 0 || policy == BoundaryPolicy::AllowMmuFallback)
                && operators + extra <= self.mmus;
            if !legal { return Ok(Trial::NoFit(format!("window {w:?} requires {occupied} holds and {operators} compute sites"))); }
            boundary.extend(carried.into_iter().filter(|(_, c)| *c >= w.end));
            Ok(Trial::Fits(Packed { serial: self.serial, boundary, mmu_holds: extra }))
        }
    }

    #[test]
    fn expansion_rebuilds_boundaries_and_rolls_back_exact_packing() {
        let mut b = Fixture { operators: vec![1,1,1], edges: vec![(0,1)], pmus:1, mmus:2, serial:0 };
        let p = search(3,&mut b).unwrap();
        assert_eq!(p.folds.iter().map(|f|f.units.clone()).collect::<Vec<_>>(),vec![0..2,2..3]);
        assert!(p.folds[0].packing.boundary.is_empty(),"internalized edge no longer needs a boundary buffer");
        assert_eq!(p.folds[0].packing.serial,2,"failed extension must not replace accepted packing");
        assert_eq!(p.attempts.iter().filter(|a|a.units==(0..3)).count(),2);
    }

    #[test]
    fn ordinary_boundary_pmus_are_preferred() {
        let mut b = Fixture { operators:vec![1,1],edges:vec![(0,1)],pmus:1,mmus:1,serial:0 };
        let p = search(2,&mut b).unwrap();
        assert_eq!(p.folds[0].boundary_policy,BoundaryPolicy::OrdinaryPmu);
        assert_eq!(p.folds[0].packing.mmu_holds,0);
        assert_eq!(p.attempts.iter().filter(|a|a.units==(0..1)).count(),1);
    }

    #[test]
    fn mmu_boundary_fallback_is_only_used_after_failed_normal_trial() {
        let mut b = Fixture { operators:vec![1,2],edges:vec![(0,1)],pmus:0,mmus:2,serial:0 };
        let failure = search(2,&mut b).unwrap_err();
        assert_eq!(failure.committed[0].boundary_policy,BoundaryPolicy::AllowMmuFallback);
        assert_eq!(failure.committed[0].packing.mmu_holds,1);
        assert_eq!(failure.units,1..2,"the pinned boundary host cannot be reused by the consumer's compute");
        assert!(!failure.attempts[0].fitted);
        assert!(failure.attempts[1].fitted);
    }

    #[test]
    fn minimal_unit_failure_is_reported_without_changing_annotations() {
        let mut b = Fixture { operators:vec![3],edges:vec![],pmus:1,mmus:2,serial:0 };
        let f=search(1,&mut b).unwrap_err();
        assert_eq!(f.units,0..1);assert!(f.committed.is_empty());assert_eq!(f.attempts.len(),2);
    }

    #[test]
    fn malformed_graph_or_backend_error_is_not_treated_as_capacity_failure() {
        struct Broken;
        impl PackingBackend for Broken {
            type Packing=();
            fn try_pack(&mut self,_:&[Fold<()>],_:Range<usize>,_:BoundaryPolicy)->Result<Trial<()>,String>{Err("missing producer".into())}
        }
        let f=search(2,&mut Broken).unwrap_err();
        assert_eq!(f.error,"missing producer");assert!(f.attempts.is_empty());
    }

    #[test]
    fn empty_program_never_calls_backend() {
        let mut b=Fixture{operators:vec![],edges:vec![],pmus:0,mmus:0,serial:0};
        assert!(search(0,&mut b).unwrap().folds.is_empty());assert_eq!(b.serial,0);
    }
}
