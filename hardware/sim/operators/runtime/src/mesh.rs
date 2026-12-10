//! OOC transport reference: bounded, shared directed mesh links.
//! This does not replace the placed Bluespec routers. Each physical direction
//! admits one tile/clock, has L-cycle data and credit pipelines, and shares
//! 2L+2 receiver slots across all logical routes using that direction.
use std::collections::{BTreeMap,VecDeque};
use anyhow::{ensure,Result};
struct Flow<T>{route:Vec<usize>,ingress:VecDeque<T>,hops:Vec<VecDeque<(u64,T)>>,depth:usize}
struct Edge{users:Vec<(usize,usize)>,cursor:usize,credits:usize,returns:VecDeque<u64>}
pub struct Mesh<T>{flows:Vec<Flow<T>>,edges:Vec<Edge>,latency:u64,pub admitted:Vec<u64>,pub peak_reserved:Vec<usize>}
impl<T> Mesh<T>{
 pub fn new(routes:Vec<Vec<(usize,usize)>>,latency:u64,depths:Vec<usize>)->Result<Self>{
  ensure!(latency>0&&latency<=4096&&routes.len()==depths.len()&&depths.iter().all(|d|*d>0),"invalid mesh configuration");
  let mut ids=BTreeMap::new();
  for route in &routes {for &(a,b) in route {ensure!(a!=b,"self hop");let n=ids.len();ids.entry((a,b)).or_insert(n);}}
  let cap=2*latency as usize+2;
  let mut edges:Vec<_>=(0..ids.len()).map(|_|Edge{users:vec![],cursor:0,credits:cap,returns:VecDeque::new()}).collect();
  let flows=routes.into_iter().zip(depths).enumerate().map(|(f,(r,depth))|{
   let route:Vec<_>=r.into_iter().map(|e|ids[&e]).collect();
   for (h,e) in route.iter().enumerate(){edges[*e].users.push((f,h));}
   Flow{hops:(0..route.len()).map(|_|VecDeque::new()).collect(),route,ingress:VecDeque::new(),depth}
  }).collect();
  Ok(Self{flows,admitted:vec![0;edges.len()],peak_reserved:vec![0;edges.len()],edges,latency})
 }
 pub fn remote(&self,f:usize)->bool{!self.flows[f].route.is_empty()}
 pub fn can_push(&self,f:usize)->bool{self.flows[f].ingress.len()<self.flows[f].depth}
 pub fn push(&mut self,f:usize,t:T){assert!(self.remote(f)&&self.can_push(f));self.flows[f].ingress.push_back(t);}
 pub fn peek(&self,f:usize,cycle:u64)->Option<&T>{self.flows[f].hops.last()?.front().filter(|(t,_)|*t<=cycle).map(|(_,v)|v)}
 pub fn pop(&mut self,f:usize,cycle:u64)->T{
  assert!(self.peek(f,cycle).is_some());let flow=&mut self.flows[f];let e=*flow.route.last().unwrap();
  self.edges[e].returns.push_back(cycle+self.latency);flow.hops.last_mut().unwrap().pop_front().unwrap().1
 }
 pub fn advance(&mut self,cycle:u64){
  for edge in &mut self.edges {while edge.returns.front().is_some_and(|t|*t<=cycle){edge.returns.pop_front();edge.credits+=1;}}
  let mut selected=vec![];
  for (e,edge) in self.edges.iter().enumerate(){
   if edge.credits==0{continue;}
   for offset in 0..edge.users.len(){
    let pos=(edge.cursor+offset)%edge.users.len();let (f,h)=edge.users[pos];let flow=&self.flows[f];
    let ready=if h==0{!flow.ingress.is_empty()}else{flow.hops[h-1].front().is_some_and(|(t,_)|*t<=cycle)};
    if ready{selected.push((e,pos,f,h));break;}
   }
  }
  for (e,pos,f,h) in selected {
   let flow=&mut self.flows[f];
   let token=if h==0{flow.ingress.pop_front().unwrap()}else{
    self.edges[flow.route[h-1]].returns.push_back(cycle+self.latency);flow.hops[h-1].pop_front().unwrap().1
   };
   flow.hops[h].push_back((cycle+self.latency,token));
   let edge=&mut self.edges[e];edge.credits-=1;edge.cursor=(pos+1)%edge.users.len();
   self.admitted[e]+=1;self.peak_reserved[e]=self.peak_reserved[e].max(2*self.latency as usize+2-edge.credits);
  }
 }
}
#[cfg(test)]mod tests{
 use super::*;
 #[test]fn private_duplex_one_and_two_hops_sustain_one_tile_per_clock(){
  for hops in [1,2]{
   let forward=(0..hops).map(|i|(i,i+1)).collect();let backward=(0..hops).rev().map(|i|(i+1,i)).collect();
   let mut m=Mesh::new(vec![forward,backward],512,vec![2,2]).unwrap();let mut sent=[0,0];let mut received=[0,0];let mut last=[None,None];
   for cycle in 0..11000{
    m.advance(cycle);
    for f in 0..2{
     if m.peek(f,cycle).is_some(){assert_eq!(m.pop(f,cycle),received[f]);received[f]+=1;if let Some(t)=last[f]{assert_eq!(cycle-t,1);}last[f]=Some(cycle);}
     if sent[f]<8193&&m.can_push(f){m.push(f,sent[f]);sent[f]+=1;}
    }
   }
   assert_eq!(received,[8193,8193]);assert_eq!(last,[Some(8192+1+512*hops as u64);2]);
  }
 }
 #[test]fn contention_is_shared_and_backpressure_is_lossless(){
  let mut m=Mesh::new(vec![vec![(0,1)];3],17,vec![2;3]).unwrap();let mut sent=[0;3];let mut got=[0;3];
  for cycle in 0..5000{
   let before=m.admitted[0];m.advance(cycle);assert!(m.admitted[0]-before<=1);
   for f in 0..3{
    if !(100..500).contains(&cycle)&&m.peek(f,cycle).is_some(){assert_eq!(m.pop(f,cycle),got[f]);got[f]+=1;}
    if sent[f]<500&&m.can_push(f){m.push(f,sent[f]);sent[f]+=1;}
   }
  }
  assert_eq!(got,[500;3]);assert_eq!(m.admitted,[1500]);assert!(m.peak_reserved[0]<=36);
 }
}
