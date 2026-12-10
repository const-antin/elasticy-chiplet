// Diagnostic ONLY: removes DRAM timing; preserves bounded per-lane reservations.
#include <array>
#include <deque>
#include <cassert>
#include <cstdlib>
#include <cstdint>
#include <cstdio>
struct Item{uint64_t ready;uint32_t tag;};
static std::array<std::deque<Item>,32> q;
static uint64_t cycle=0,issued=0,returned=0,highwater=0,latency=64;
static std::array<bool,32> sent{},popped{};
extern "C" uint32_t ramio_create(uint32_t chip,uint64_t period){assert(chip==0);if(auto x=std::getenv("RAMIO_IDEAL_LATENCY"))latency=std::strtoull(x,nullptr,10);return 1;}
extern "C" uint8_t ramio_send(uint32_t h,uint32_t lane,uint64_t addr,uint32_t tag,uint8_t valid){
 if(!valid)return 0;assert(h==1&&lane<32&&((addr>>5)&31)==lane);
 if(sent[lane]||q[lane].size()>=256)return 0;
 q[lane].push_back(Item{cycle+latency,tag});sent[lane]=true;issued++;if(issued-returned>highwater)highwater=issued-returned;return 1;
}
extern "C" void ramio_tick(uint32_t h){assert(h==1);cycle++;sent.fill(false);popped.fill(false);}
extern "C" uint64_t ramio_pop(uint32_t h,uint32_t l){assert(h==1&&l<32);if(q[l].empty()||popped[l]||q[l].front().ready>cycle)return 0;auto t=q[l].front().tag;q[l].pop_front();popped[l]=true;returned++;return (uint64_t(1)<<32)|t;}
extern "C" uint64_t ramio_stat(uint32_t h,uint32_t f){assert(h==1);switch(f){case 0:return cycle;case 2:return issued;case 3:return returned;case 5:return highwater;case 6:return 0;default:return 0;}}
extern "C" void ramio_destroy(uint32_t h){assert(issued==returned);printf("IDEAL_ONLY latency=%llu highwater=%llu\n",(unsigned long long)latency,(unsigned long long)highwater);}
