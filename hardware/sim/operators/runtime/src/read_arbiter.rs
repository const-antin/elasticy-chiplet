//! Registered request arbitration: bounded non-bankable read grants/chiplet/clock.
use anyhow::{ensure,Result};
use serde::{Deserialize,Serialize};
#[derive(Clone,Copy,Deserialize,Serialize,Debug)]
pub struct Client { pub chiplet:usize, pub phase:u32 }
pub struct Arbiter {
 pub credits:usize, pub clients:Vec<Option<Client>>, groups:Vec<Vec<usize>>, cursor:Vec<usize>,
 pub wanted:Vec<bool>, pub grants:Vec<u64>, pub issued:Vec<u64>,
 pub contested_cycles:Vec<u64>, pub idle_cycles:Vec<u64>,
}
impl Arbiter {
 pub fn new(chiplets:usize,clients:Vec<Option<Client>>)->Result<Self>{
  Self::with_credits(chiplets,clients,1)
 }
 pub fn with_credits(chiplets:usize,clients:Vec<Option<Client>>,credits:usize)->Result<Self>{
  ensure!(chiplets>0 && credits>0,"read arbitration requires chiplets and positive credits");
  let mut groups=vec![vec![];chiplets];
  for (i,c) in clients.iter().enumerate(){if let Some(c)=c{ensure!(c.chiplet<chiplets,"invalid read owner");groups[c.chiplet].push(i);}}
  let n=clients.len();Ok(Self{credits,clients,groups,cursor:vec![0;chiplets],wanted:vec![false;n],grants:vec![0;n],issued:vec![0;n],contested_cycles:vec![0;chiplets],idle_cycles:vec![0;chiplets]})
 }
 pub fn select(&mut self)->Vec<bool>{
  let mut selected=vec![false;self.clients.len()];
  for (chip,g) in self.groups.iter().enumerate(){
   let mut active:Vec<_>=g.iter().copied().enumerate().filter(|(_,i)|self.wanted[*i]).collect();
   if active.is_empty(){self.idle_cycles[chip]+=1;continue;}
   if active.len()>self.credits{self.contested_cycles[chip]+=1;}
   let start=self.cursor[chip];
   active.sort_by_key(|(pos,i)| (self.clients[*i].unwrap().phase, (pos+g.len()-start)%g.len()));
   for &(pos,i) in active.iter().take(self.credits){
    selected[i]=true;self.grants[i]+=1;self.cursor[chip]=(pos+1)%g.len();
   }
  }
  selected
 }
}
#[cfg(test)] mod tests{
 use super::*;
 #[test]fn phase_priority_round_robin_and_independent_chips(){
  let mut a=Arbiter::new(2,vec![Some(Client{chiplet:0,phase:7}),Some(Client{chiplet:0,phase:1}),Some(Client{chiplet:0,phase:1}),Some(Client{chiplet:1,phase:9})]).unwrap();
  a.wanted=vec![true;4];assert_eq!(a.select(),vec![false,true,false,true]);assert_eq!(a.select(),vec![false,false,true,true]);
  a.wanted[1]=false;a.wanted[2]=false;assert_eq!(a.select(),vec![true,false,false,true]);
  a.wanted=vec![false;4];assert_eq!(a.select(),vec![false;4]);a.wanted[0]=true;assert_eq!(a.select(),vec![true,false,false,false]);
 }
 #[test]fn four_credits_are_shared_prioritized_and_not_banked(){
  let clients=(0..12).map(|i|Some(Client{chiplet:i/6,phase:if i%6<2{0}else{3}})).collect();
  let mut a=Arbiter::with_credits(2,clients,4).unwrap();
  a.wanted=vec![true;12];
  assert_eq!(a.select(),vec![true,true,true,true,false,false,true,true,true,true,false,false]);
  assert_eq!(a.select(),vec![true,true,false,false,true,true,true,true,false,false,true,true]);
  a.wanted=vec![false;12];for _ in 0..10{assert!(!a.select().iter().any(|v|*v));}
  a.wanted=vec![true;12];assert_eq!(a.select().iter().filter(|v|**v).count(),8);
 }
 #[test]fn four_credit_randomized_budget_and_priority(){
  let clients=(0..131).map(|i|Some(Client{chiplet:i%8,phase:(i%7)as u32})).collect();
  let mut a=Arbiter::with_credits(8,clients,4).unwrap();let mut seed=13u64;
  for _ in 0..2000{
   for w in &mut a.wanted{seed=seed.wrapping_mul(6364136223846793005).wrapping_add(1);*w=seed>>63!=0;}
   let s=a.select();
   assert!(s.iter().enumerate().all(|(i,w)|!*w||a.wanted[i]));
   for chip in 0..8{
    let mut requested:Vec<_>=(0..131).filter(|i|a.clients[*i].unwrap().chiplet==chip&&a.wanted[*i]).map(|i|a.clients[i].unwrap().phase).collect();
    let mut granted:Vec<_>=(0..131).filter(|i|a.clients[*i].unwrap().chiplet==chip&&s[*i]).map(|i|a.clients[i].unwrap().phase).collect();
    requested.sort();requested.truncate(4);granted.sort();assert_eq!(granted,requested);
   }
  }
 }
 #[test]fn deterministic_randomized_budget_and_priority(){
  let clients:Vec<_>=(0..127).map(|i|Some(Client{chiplet:i%16,phase:(i%13)as u32})).collect();let mut a=Arbiter::new(16,clients).unwrap();let mut seed=31u64;
  for _ in 0..1000{for w in &mut a.wanted{seed=seed.wrapping_mul(6364136223846793005).wrapping_add(1);*w=seed>>63!=0;}
   let s=a.select();for chip in 0..16{let req:Vec<_>=(0..127).filter(|i|a.clients[*i].unwrap().chiplet==chip&&a.wanted[*i]).collect();let wins:Vec<_>=(0..127).filter(|i|a.clients[*i].unwrap().chiplet==chip&&s[*i]).collect();assert_eq!(wins.len(),usize::from(!req.is_empty()));if let Some(i)=wins.first(){assert_eq!(a.clients[*i].unwrap().phase,req.iter().map(|j|a.clients[*j].unwrap().phase).min().unwrap());}}}
 }
}
