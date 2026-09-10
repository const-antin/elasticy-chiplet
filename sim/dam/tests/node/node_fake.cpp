#include <cstdint>
#include <cstdio>
extern "C" void node_begin(uint32_t*, uint32_t, uint32_t, uint32_t, uint32_t);
extern "C" void node_input(uint32_t*, uint32_t);
extern "C" void node_config(uint32_t*);
extern "C" uint64_t node_location();
extern "C" void node_output(uint32_t, const uint32_t*);
extern "C" void node_end(uint64_t, uint32_t, const uint32_t*, const uint32_t*);
int main() {
    for (uint64_t cycle=0;;++cycle) {
        uint32_t command[66]{}, rx[32]{}, tx[32]{}, data[34]{}, config[64]{};
        node_begin(command, 34, 64, 9, 10);
        uint32_t status=1;
        if (command[0]==4) { (void)node_location(); status=32; }
        if (command[0]==1) { node_config(config); status=9; }
        if (command[0]==2) status=17;
        for (uint32_t lane=0;lane<76;++lane) {
            uint32_t word=lane/32, bit=uint32_t(1)<<(lane%32);
            if ((command[2+word]&bit) && (command[34+word]&bit)) {
                node_input(data,lane); node_output(lane,data); rx[word]|=bit; tx[word]|=bit;
            }
        }
        node_end(cycle,status,rx,tx);
    }
}
