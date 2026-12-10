// Process-local BDPI transport. Exactly one hardware operator per process.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cerrno>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
static int fd = -1;
static uint32_t inputs[4][64], config[512], outputs[4][64];
static uint32_t input_mask, output_mask;
static void transfer(void *p, size_t n, bool sending) {
    auto b = static_cast<char *>(p);
    while (n) {
        ssize_t k = sending ? send(fd, b, n, 0) : recv(fd, b, n, 0);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) { std::fprintf(stderr, "operator bridge disconnected\n"); std::exit(2); }
        b += k; n -= k;
    }
}
extern "C" uint64_t operator_begin(uint32_t bits, uint32_t cfg_bits) {
    if (fd < 0) {
        const char *path = std::getenv("ELASTICY_OPERATOR_SOCKET");
        if (!path || strlen(path) >= sizeof(sockaddr_un::sun_path)) std::exit(2);
        sockaddr_un address{}; address.sun_family = AF_UNIX;
        strcpy(address.sun_path, path);
        fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0 || connect(fd, reinterpret_cast<sockaddr *>(&address), sizeof(address))) {
            perror("operator connect"); std::exit(2);
        }
        uint32_t hello[] = {0x4f504552, 1, bits, cfg_bits};
        transfer(hello, sizeof hello, true);
    }
    uint32_t command[3]; transfer(command, sizeof command, false);
    if (command[0] > 2 || command[1] > 15 || command[2] > 15) std::exit(2);
    if (std::getenv("OPERATOR_BRIDGE_DEBUG")) std::fprintf(stderr, "begin %u %u %u\n", command[0], command[1], command[2]);
    input_mask = command[1]; output_mask = 0;
    memset(inputs, 0, sizeof inputs); memset(config, 0, sizeof config);
    if (command[0] == 1) transfer(config, sizeof config, false);
    for (unsigned i = 0; i < 4; ++i) if (input_mask & (1u << i)) transfer(inputs[i], sizeof inputs[i], false);
    if (std::getenv("OPERATOR_BRIDGE_DEBUG")) std::fprintf(stderr, "begin return\n");
    return command[0] | (uint64_t(command[1]) << 8) | (uint64_t(command[2]) << 16);
}
extern "C" void operator_config(uint32_t *out) { if (std::getenv("OPERATOR_BRIDGE_DEBUG")) std::fprintf(stderr, "config\n"); memcpy(out, config, sizeof config); }
extern "C" void operator_input(uint32_t *out, uint32_t lane) {
    if (lane >= 4) std::exit(2);
    memcpy(out, inputs[lane], sizeof inputs[lane]);
}
extern "C" void operator_output(uint32_t lane, const uint32_t *in) {
    if (lane >= 4 || (output_mask & (1u << lane))) std::exit(2);
    memcpy(outputs[lane], in, sizeof outputs[lane]); output_mask |= 1u << lane;
}
extern "C" void operator_end(uint64_t cycle, uint32_t accepted, uint32_t status) {
    if (std::getenv("OPERATOR_BRIDGE_DEBUG")) std::fprintf(stderr, "end %llu %u %u\n", (unsigned long long)cycle, accepted, status);
    uint32_t reply[] = {0x4f504552, uint32_t(cycle), uint32_t(cycle >> 32), accepted, output_mask, status};
    transfer(reply, sizeof reply, true);
    for (unsigned i = 0; i < 4; ++i) if (output_mask & (1u << i)) transfer(outputs[i], sizeof outputs[i], true);
}

extern "C" uint32_t dam_memory_variant() { return 1; } // local storage and off-chip spill only
extern "C" uint32_t dam_pmu_sets_limit() { return 0; } // retain compiled PMU capacity
