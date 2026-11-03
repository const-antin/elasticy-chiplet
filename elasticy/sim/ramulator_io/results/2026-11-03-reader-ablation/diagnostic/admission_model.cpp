// Test double: a shared controller slot opens only on every fourth cycle.
// This is an arbitration regression, NOT an HBM timing model.
#include <array>
#include <cassert>
#include <cstdint>
static uint64_t cycle=0,reads=0,returns=0;
static std::array<bool,16> granted{};
static std::array<uint64_t,32> reply{};
extern "C" uint32_t ramio_create(uint32_t,uint64_t){return 1;}
extern "C" uint8_t ramio_send(uint32_t,unsigned lane,uint64_t addr,uint32_t tag,uint8_t valid){
 if(!valid)return 0;assert(lane<32 && (addr>>5)==lane);
 if(cycle%4 || granted[lane%16])return 0;
 assert(!reply[lane]);reply[lane]=(uint64_t(1)<<32)|tag;granted[lane%16]=true;reads++;return 1;
}
extern "C" void ramio_tick(uint32_t){cycle++;granted.fill(false);}
extern "C" uint64_t ramio_pop(uint32_t,unsigned lane){auto r=reply[lane];reply[lane]=0;if(r)returns++;return r;}
extern "C" uint64_t ramio_stat(uint32_t,unsigned f){switch(f){case 0:return cycle;case 2:return reads;case 3:return returns;default:return 0;}}
extern "C" void ramio_destroy(uint32_t){assert(reads==returns);}
