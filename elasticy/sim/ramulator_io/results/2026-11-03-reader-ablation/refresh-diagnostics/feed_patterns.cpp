#include "ramulator_io.h"
#include <array>
#include <vector>
#include <fstream>
#include <sstream>
#include <string>
#include <cstdio>
#include <cstdlib>
#include <cassert>
int main(int argc,char**argv){
 assert(argc>=4);std::string mode=argv[1];unsigned mib=std::stoul(argv[2]);unsigned rotate=std::stoi(argv[3]);
 std::array<std::vector<uint64_t>,32> pattern;
 uint64_t span=1024;
 if(mode=="replay"){
  assert(argc==5);std::ifstream f(argv[4]);assert(f);std::string line;std::getline(f,line);uint64_t high=0;
  while(std::getline(f,line)){
   std::stringstream ss(line);std::array<std::string,7> a;for(auto&s:a)std::getline(ss,s,',');
   if(a[0]!="burst")continue;unsigned l=std::stoul(a[3]);auto addr=std::stoull(a[4]);pattern[l].push_back(addr);if(addr+32>high)high=addr+32;
  }span=high;for(auto&v:pattern)assert(v.size()==pattern[0].size());
 }else for(unsigned l=0;l<32;l++){
  if(mode=="linear" || mode=="clustered" || mode=="rowhot" || mode=="clusteredhot")pattern[l].push_back(l*32);
  else if(mode=="swap-pc1"){span=2048;pattern[l].push_back(l*32+(l>=16?1024:0));pattern[l].push_back(l*32+(l>=16?0:1024));}
  else assert(false);
 }
 auto h=ramio_create(0,1000000);uint64_t per_lane=uint64_t(mib)*1024*1024/32/32,done=0,cycle=0,attempts=0;
 std::array<uint64_t,32> sent{};std::array<bool,16> upper{};
 while(done<per_lane*32 && cycle<2000000){
  std::array<bool,32> accepted{};
  for(unsigned k=0;k<32;k++){
   unsigned l=rotate==2 ? k%16+16*((k/16)^unsigned(upper[k%16])) : (k+(rotate==1 && cycle%2?16:0))%32;auto i=sent[l];if(i>=per_lane)continue;
   uint64_t addr=pattern[l][i%pattern[l].size()]+(i/pattern[l].size())*span;if(mode=="rowhot")addr=l*32+(i%1024)*1024;
   if(mode=="clustered" || mode=="clusteredhot"){
     auto j=mode=="clusteredhot"?i%1024:i;
     auto mapped=(j&15)|(((j>>9)&1)<<4)|(((j>>4)&31)<<5)|((j>>10)<<10);
     addr=l*32+mapped*1024;
   }
   attempts++;
   if(ramio_send(h,l,addr,uint32_t(i+1))){sent[l]++;accepted[l]=true;}
  }
  if(rotate==2)for(unsigned c=0;c<16;c++){unsigned f=c+(upper[c]?16:0),s=c+(upper[c]?0:16);if(accepted[f]&&!accepted[s])upper[c]=!upper[c];}
  ramio_tick(h);for(unsigned l=0;l<32;l++)if(ramio_pop(h,l))done++;cycle++;
 }
 assert(done==per_lane*32);assert(ramio_stat(h,2)==done && ramio_stat(h,3)==done);
 printf("FEED mode=%s rotate=%d MiB=%u cycles=%llu GBps=%.6f rejected=%llu highwater=%llu\n",mode.c_str(),int(rotate),mib,(unsigned long long)cycle,double(mib)*1024*1024/cycle,(unsigned long long)(attempts-done),(unsigned long long)ramio_stat(h,5));ramio_destroy(h);
}
