// Partial native transactions must complete without waiting for missing bytes.
// Adjacent halves of one tile coalesce; distinct tile reads do not become hits.
#include "ramulator_io.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <unordered_set>
int main(){
 auto h=ramio_create(0,1000000);unsigned tx=ramio_stat(h,12);
 assert(tx==32 || tx==64);
 auto drain=[&](unsigned count){unsigned got=0;for(unsigned c=0;c<10000 && got<count;c++){ramio_tick(h);for(unsigned l=0;l<32;l++)if(ramio_pop(h,l))got++;}assert(got==count);};
 assert(ramio_send(h,0,0,1));assert(ramio_send(h,1,32,1));drain(2);
 assert(ramio_stat(h,10)==64/tx && ramio_stat(h,11)==64);
 assert(ramio_send(h,0,0,2));drain(1); // missing half, must not deadlock
 assert(ramio_stat(h,11)==64+tx);
 assert(ramio_send(h,0,0,3));assert(ramio_send(h,1,32,4));drain(2);
 assert(ramio_stat(h,11)==64+3*tx); // separate tile tags: separate transfers
 assert(ramio_stat(h,2)==5 && ramio_stat(h,3)==5);
 ramio_destroy(h);puts("RAMIO_NATIVE_PASS");
}
