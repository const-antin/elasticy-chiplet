#include <cstdint>
#include <cstdlib>
#include <vector>

extern "C" void node_begin_v5(uint32_t*, uint32_t, uint32_t, uint32_t, uint32_t,
                                uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                                uint32_t, uint32_t, uint32_t, uint32_t);
extern "C" void node_input(uint32_t*, uint32_t);
extern "C" uint64_t node_location();
extern "C" void node_output(uint32_t, const uint32_t*);
extern "C" void node_end(uint64_t, uint32_t, const uint32_t*, const uint32_t*);

int main() {
    const bool hybrid = std::getenv("DAM_TEST_HYBRID") != nullptr;
    const bool mutate = std::getenv("DAM_TEST_MUTATE") != nullptr;
    const bool unack = std::getenv("DAM_TEST_UNACK") != nullptr;
    const bool bad_output = std::getenv("DAM_TEST_BAD_OUTPUT") != nullptr;
    const uint32_t lanes = hybrid ? 190 : 76;
    const uint32_t words = hybrid ? 43 : 34;
    for (uint64_t cycle = 0;; ++cycle) {
        uint32_t command[66]{}, rx[32]{}, tx[32]{};
        const uint32_t control_bits = hybrid ? 472 : 30;
        node_begin_v5(command, words, 64, 9, 10, hybrid ? 1 : 0,
                      hybrid ? 1364 : 1088, control_bits + (mutate && cycle ? 1 : 0),
                      hybrid ? 4 : 0, hybrid ? 2 : 0, hybrid ? 2 : 0,
                      hybrid ? 4 : 0, 2, 2);
        uint32_t status = 1;
        if (command[0] == 4) { (void)node_location(); status = 32; }
        for (uint32_t lane = 0; lane < lanes; ++lane) {
            const uint32_t word = lane / 32, bit = uint32_t(1) << (lane % 32);
            if (command[2 + word] & bit) {
                if (!unack && (hybrid || (command[34 + word] & bit))) rx[word] |= bit;
                if (command[34 + word] & bit) {
                    std::vector<uint32_t> data(words);
                    node_input(data.data(), lane);
                    if (bad_output && lane == 38) data[hybrid ? 15 : 1] = 1;
                    node_output(lane, data.data());
                    tx[word] |= bit;
                }
            }
        }
        node_end(cycle, status, rx, tx);
    }
}
