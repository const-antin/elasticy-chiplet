// Direct Ramulator injection with the same 256-tile window, 2 admissions and
// retirements/cycle, per-reader FIFO order, and <=1 burst/lane/cycle as BSV.
#include "ramulator_io.h"
#include <array>
#include <deque>
#include <unordered_map>
#include <cstdio>
#include <cstdlib>
#include <cassert>
struct Tile {unsigned reader;uint64_t address;uint32_t issued=0,done=0,mask;unsigned bank;};
int main(int argc,char**argv){
 unsigned n=argc>1?std::atoi(argv[1]):16,count=argc>2?std::atoi(argv[2]):1024;
 uint64_t period=std::getenv("RAMULATOR_FABRIC_PERIOD_FS")?std::strtoull(std::getenv("RAMULATOR_FABRIC_PERIOD_FS"),nullptr,0):1000000;
 assert(n>0&&n<=16);auto h=ramio_create(0,period);
 unsigned physical=std::getenv("RAMIO_PHYSICAL_READERS")?std::atoi(std::getenv("RAMIO_PHYSICAL_READERS")):n;
 std::array<std::deque<unsigned>,16> issue,order;
 std::array<unsigned,16> sent{},got{},used{};
 std::array<unsigned,32> rr{};
 std::array<bool,16> upper_first{};
 std::unordered_map<unsigned,Tile> live;
 unsigned next=1,ar=0,retire=0,returned=0,cycle=0;
 std::array<unsigned,2> bankused{},retire_rr{};
 bool rotate=std::getenv("ROTATE_SLOTS");
 while(returned<n*count && cycle<2000000){
  unsigned admissions=0,start=ar,selected=0;
  for(unsigned idx=0;idx<2;idx++){
   unsigned bank=idx^(rotate?(cycle&1):0);
   for(unsigned k=0;k<n;k++){
    unsigned r=(start+k)%n,reserve=0;for(unsigned j=0;j<physical;j++)if(j!=r&&used[j]<4)reserve+=4-used[j];
    if(!(selected&(1<<r)) && sent[r]<count && issue[r].size()<4 && live.size()<256-reserve && bankused[bank]<128){
     uint64_t address=(std::getenv("CONTIGUOUS") ? uint64_t(r)*count+sent[r] : uint64_t(sent[r])*n+r)*512;
     uint32_t mask=((address>>5)&31)==0?0xffff:0xffff0000;
     live.emplace(next,Tile{r,address,0,0,mask,bank});issue[r].push_back(next);order[r].push_back(next);next++;sent[r]++;used[r]++;bankused[bank]++;admissions++;ar=(r+1)%n;selected|=1<<r;break;
    }
   }
  }
  std::array<bool,32> accepted{};
  for(unsigned slot=0;slot<32;slot++){
   unsigned c=slot/2,l=c+16*((slot%2)^unsigned(upper_first[c]));
   for(unsigned k=0;k<n;k++){
   unsigned r=(rr[l]+k)%n;if(issue[r].empty())continue;
   unsigned id=issue[r].front();auto&t=live.at(id);uint32_t bit=uint32_t(1)<<l;
   if(!(t.mask&bit)||(t.issued&bit))continue;
   uint64_t addr=(t.address&~uint64_t(31))+((l-((t.address>>5)&31))&31)*32;
   if(ramio_send(h,l,addr,id)){t.issued|=bit;rr[l]=(r+1)%n;accepted[l]=true;}break;
  }
  }
  for(unsigned c=0;c<16;c++){
   unsigned first=c+(upper_first[c]?16:0),second=c+(upper_first[c]?0:16);
   if(accepted[first]&&!accepted[second])upper_first[c]=!upper_first[c];
  }
  for(unsigned r=0;r<n;r++)if(!issue[r].empty()){auto&t=live.at(issue[r].front());if(t.issued==t.mask)issue[r].pop_front();}
  ramio_tick(h);
  for(unsigned l=0;l<32;l++)if(auto v=ramio_pop(h,l))live.at(uint32_t(v)).done|=uint32_t(1)<<l;
  for(unsigned bank=0;bank<2;bank++){
   start=retire_rr[bank];
   for(unsigned k=0;k<n;k++){
    unsigned r=(start+k)%n;if(order[r].empty())continue;
    unsigned id=order[r].front();auto&t=live.at(id);if(t.bank!=bank)continue;
    if(t.done==t.mask){bankused[bank]--;live.erase(id);order[r].pop_front();used[r]--;got[r]++;returned++;}
    retire_rr[bank]=(r+1)%n;break;
   }
  }
  cycle++;
 }
 assert(returned==n*count && ramio_stat(h,2)==uint64_t(n)*count*16);
 printf("RAMIO_REFERENCE readers=%u tiles=%u cycles=%u GBps=%.3f\n",n,returned,cycle,double(returned)*512/cycle*1000000/period);
 ramio_destroy(h);
}
