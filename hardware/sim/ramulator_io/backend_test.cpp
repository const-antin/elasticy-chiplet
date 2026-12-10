#include "ramulator_io.h"
#include <cstdio>
#include <cstdlib>
#include <cassert>
#include <array>
#include <unordered_set>
extern "C" uint32_t ramio_test_param(uint32_t field){
 const char* names[]={"RAMIO_TEST_READERS","RAMIO_TEST_TILES","RAMIO_TEST_STALL","RAMULATOR_FABRIC_PERIOD_FS"};
 const uint32_t defaults[]={16,1024,0,1000000};assert(field<4);
 const char*v=std::getenv(names[field]);return v?std::strtoul(v,nullptr,0):defaults[field];
}
#ifndef RAMIO_BSV_LINK
int main(){
 uint64_t period=ramio_test_param(3);auto a=ramio_create(0,period),b=ramio_create(1,period);
 assert(a!=b);auto tick_fs=ramio_stat(a,6);assert(tick_fs>0);
 for(unsigned l=0;l<32;l++)assert(ramio_send(a,l,l*32,1));
 for(unsigned i=0;i<200;i++)ramio_tick(b);
 assert(ramio_stat(a,0)==0 && ramio_stat(a,3)==0);
 for(unsigned l=0;l<32;l++)assert(ramio_pop(a,l)==0 && ramio_pop(b,l)==0);
 unsigned got=0;
 for(unsigned i=0;i<1000 && got<32;i++){ramio_tick(a);for(unsigned l=0;l<32;l++)if(auto v=ramio_pop(a,l)){assert(v==((uint64_t(1)<<32)|1));got++;}}
 assert(got==32);assert(ramio_stat(b,2)==0);
 // Reserve completions, then block their consumer. Backend must reject new
 // submissions at the finite bound while still ticking and finishing reads.
 unsigned sent=0;for(unsigned i=0;i<20000;i++){if(ramio_send(a,0,uint64_t(sent)*1024,2+sent))sent++;ramio_tick(a);}
 assert(sent==256);
 unsigned drained=0;for(unsigned i=0;i<20000 && drained<sent;i++){ramio_tick(a);if(ramio_pop(a,0))drained++;}
 assert(drained==sent);
 printf("RAMIO_BACKEND_PASS tick_fs=%llu isolation=1 bounded_completion=256 clock_ticks=%llu\n",(unsigned long long)ramio_stat(a,6),(unsigned long long)ramio_stat(b,1));
 assert(ramio_stat(b,1)==(200ULL*period)/tick_fs);
 ramio_destroy(a);ramio_destroy(b);
}
#endif
