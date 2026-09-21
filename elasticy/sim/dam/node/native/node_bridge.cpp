// Process-local BDPI transport. Packed BSV vectors use least-significant u32 first.
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <climits>
#include <csignal>
#include <ctime>
#include <inttypes.h>
#ifdef __APPLE__
#include <pthread.h>
#endif
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <vector>

namespace {
constexpr uint32_t magic = 0x43484c54, max_lanes = 1024, mask_capacity = 32;
int socket_fd = -1;
uint32_t dw = 0, cw = 0, grid_w = 0, grid_h = 0, lanes = 0, mask_words = 0;
// Off-chip credit is arbitrated chip-wide by the driver (GH #49): one word of
// grants per step, low 8 bits reads and next 8 writes, handed to the model in
// the begin frame's reserved slot. Wants come back in spare status bits.
uint32_t offchip_grants = 0;
uint32_t input_mask[mask_capacity]{}, ready_mask[mask_capacity]{}, staged_mask[mask_capacity]{};
bool frame_open = false, location_seen = false, start_seen = false;
uint32_t frame_opcode = 0;
uint64_t location = 0, scheduler_corner = 0;
uint64_t cpu_start_ns = 0, wall_start_ns = 0;
std::vector<uint32_t> config, inputs, outputs;
bool bit(const uint32_t* mask, uint32_t lane) { return (mask[lane / 32] >> (lane % 32)) & 1u; }
void set_bit(uint32_t* mask, uint32_t lane) { mask[lane / 32] |= uint32_t(1) << (lane % 32); }
[[noreturn]] void fail(const char* message) {
    std::fprintf(stderr, "node transport: %s (errno=%d: %s)\n", message, errno, std::strerror(errno));
    if (socket_fd >= 0) ::close(socket_fd);
    std::exit(2);
}
uint64_t clock_ns(clockid_t clock) {
    timespec sample{};
    if (::clock_gettime(clock, &sample)) fail("clock sampling failed");
    return uint64_t(sample.tv_sec) * 1000000000u + uint64_t(sample.tv_nsec);
}
void report_timing() {
    const uint64_t cpu_ns = clock_ns(CLOCK_PROCESS_CPUTIME_ID) - cpu_start_ns;
    const uint64_t wall_end_ns = clock_ns(CLOCK_MONOTONIC);
    std::fprintf(stderr, "DAM_NODE_TIMING cpu_ns=%" PRIu64 " wall_start_ns=%" PRIu64 " wall_end_ns=%" PRIu64 "\n",
                 cpu_ns, wall_start_ns, wall_end_ns);
    std::fflush(stderr);
}
uint32_t env_number(const char* name, uint32_t fallback) {
    const char* value = std::getenv(name);
    if (!value) return fallback;
    char* end = nullptr;
    errno = 0;
    unsigned long parsed = std::strtoul(value, &end, 10);
    if (!*value || *value == '-' || errno || *end || parsed > UINT32_MAX) fail("invalid integer environment value");
    return static_cast<uint32_t>(parsed);
}
void transfer(void* buffer, size_t bytes, bool writing) {
    auto* p = static_cast<unsigned char*>(buffer);
    while (bytes) {
        ssize_t n = writing ? ::write(socket_fd, p, bytes) : ::read(socket_fd, p, bytes);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) fail(writing ? "socket write failed" : "socket read failed/closed");
        p += n; bytes -= static_cast<size_t>(n);
    }
}
uint32_t read_word() {
    unsigned char p[4]; transfer(p, 4, false);
    return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
}
void write_word(uint32_t word) {
    unsigned char p[4] = {static_cast<unsigned char>(word), static_cast<unsigned char>(word >> 8), static_cast<unsigned char>(word >> 16), static_cast<unsigned char>(word >> 24)};
    transfer(p, 4, true);
}
void connect_socket(uint32_t data_words, uint32_t config_words, uint32_t width, uint32_t height) {
    // Shape is whatever the node's tile map says: a design's nodes are corner,
    // edge and interior slices of one chip, so width is not necessarily odd and
    // height is not necessarily width+1 (those held only for a replicated
    // (2n+1)x(2n+2) tile). Only the coordinate space and lane budget bind here.
    if (data_words != 34 || config_words == 0 || config_words > 4096 ||
        width < 1 || width > 64 || height < 1 || height > 64)
        fail("invalid geometry/vector size");
    lanes = 4 * (width + height);
    if (lanes > max_lanes) fail("lane capacity exceeded");
    mask_words = (lanes + 31) / 32;
    dw = data_words; cw = config_words; grid_w = width; grid_h = height;
    const char* path = std::getenv("DAM_NODE_SOCKET");
    sockaddr_un address{}; address.sun_family = AF_UNIX;
    if (!path || !*path || std::strlen(path) >= sizeof(address.sun_path)) fail("invalid DAM_NODE_SOCKET");
    std::strcpy(address.sun_path, path);
    std::signal(SIGPIPE, SIG_IGN);
    socket_fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (socket_fd < 0) fail("socket creation failed");
    uint32_t seconds = env_number("DAM_NODE_TIMEOUT_SECS", 60);
    if (!seconds || seconds > 86400) fail("invalid socket timeout");
    timeval timeout{static_cast<time_t>(seconds), 0};
    if (::setsockopt(socket_fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
        ::setsockopt(socket_fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout))) fail("socket timeout setup failed");
    if (::connect(socket_fd, reinterpret_cast<sockaddr*>(&address), sizeof(address))) fail("socket connect failed");
    config.resize(cw); inputs.resize(lanes * dw); outputs.resize(lanes * dw);
    for (uint32_t word : {magic, 5u, lanes, dw, cw, width, height}) write_word(word);
}
}
extern "C" void node_begin(uint32_t* result, uint32_t data_words, uint32_t config_words, uint32_t width, uint32_t height) {
    if (socket_fd < 0) {
#ifdef __APPLE__
        std::fprintf(stderr, "DAM_NODE_STACK bytes=%zu\n", pthread_get_stacksize_np(pthread_self()));
#endif
        wall_start_ns = clock_ns(CLOCK_MONOTONIC);
        cpu_start_ns = clock_ns(CLOCK_PROCESS_CPUTIME_ID);
        connect_socket(data_words, config_words, width, height);
    }
    if (frame_open || dw != data_words || cw != config_words || grid_w != width || grid_h != height) fail("invalid begin sequence/geometry");
    uint32_t opcode = read_word(), count = read_word(), input_count = read_word(), masks = read_word();
    offchip_grants = read_word();
    if (opcode > 4 || masks != mask_words || input_count > lanes ||
        count != (opcode == 1 ? cw : opcode == 4 ? 4u : 0u)) fail("invalid request header");
    std::memset(ready_mask, 0, sizeof(ready_mask));
    for (uint32_t i = 0; i < mask_words; ++i) ready_mask[i] = read_word();
    for (uint32_t i = lanes; i < max_lanes; ++i) if (bit(ready_mask, i)) fail("ready mask padding is nonzero");
    if (opcode != 0 && input_count) fail("inputs require step opcode");
    if (opcode == 3) {
        for (auto word : ready_mask) if (word) fail("shutdown ready mask must be zero");
        report_timing(); ::close(socket_fd); socket_fd = -1; std::exit(0);
    }
    if ((!location_seen && opcode != 4) || (location_seen && opcode == 4)) fail("location must be exactly the first frame");
    if (opcode == 4) {
        for (auto word : ready_mask) if (word) fail("location request must have zero ready mask");
        uint64_t x = read_word(), y = read_word();
        if (x + grid_w > 64 || y + grid_h > 64) fail("location exceeds coordinate capacity");
        uint64_t corner_x = read_word(), corner_y = read_word();
        if (corner_x > x || corner_y > y) fail("scheduler corner exceeds node origin");
        scheduler_corner = corner_x | (corner_y << 32);
        location = x | (y << 32);
        location_seen = true;
    } else {
        if (start_seen && (opcode == 1 || opcode == 2)) fail("configuration/start after start");
        if (opcode == 2) start_seen = true;
        for (uint32_t i = 0; i < count; ++i) config[i] = read_word();
    }
    frame_opcode = opcode;
    std::memset(input_mask, 0, sizeof(input_mask));
    std::memset(staged_mask, 0, sizeof(staged_mask));
    for (uint32_t i = 0; i < input_count; ++i) {
        uint32_t lane = read_word();
        if (lane >= lanes || bit(input_mask, lane)) fail("invalid/duplicate input lane");
        set_bit(input_mask, lane);
        for (uint32_t j = 0; j < dw; ++j) inputs[lane * dw + j] = read_word();
        if (inputs[(lane + 1) * dw - 1] >> 30) fail("data padding is nonzero");
    }
    // Fixed wide BDPI result: u32 opcode, reserved, 32 input words, 32 ready words.
    result[0] = opcode; result[1] = offchip_grants;
    std::memcpy(result + 2, input_mask, sizeof(input_mask));
    std::memcpy(result + 34, ready_mask, sizeof(ready_mask));
    frame_open = true;
}
extern "C" void node_input(uint32_t* result, uint32_t lane) {
    if (!frame_open || lane >= lanes || !bit(input_mask, lane)) fail("invalid input read");
    std::memcpy(result, inputs.data() + lane * dw, dw * sizeof(uint32_t));
}
extern "C" void node_config(uint32_t* result) {
    if (!frame_open || frame_opcode != 1) fail("config outside config frame");
    std::memcpy(result, config.data(), cw * sizeof(uint32_t));
}
extern "C" uint64_t node_corner() {
    if (!frame_open || frame_opcode != 4) fail("corner outside location frame");
    return scheduler_corner;
}
extern "C" uint64_t node_location() {
    if (!frame_open || frame_opcode != 4) fail("location outside location frame");
    return location;
}
extern "C" void node_output(uint32_t lane, const uint32_t* data) {
    if (!frame_open || lane >= lanes || !bit(ready_mask, lane) || bit(staged_mask, lane)) fail("invalid/duplicate output write");
    set_bit(staged_mask, lane);
    std::memcpy(outputs.data() + lane * dw, data, dw * sizeof(uint32_t));
}
extern "C" void node_end(uint64_t cycle, uint32_t flags, const uint32_t* rxmask, const uint32_t* txmask) {
    // Bits 8..23 carry this node's off-chip wants; 6..7 and 24..31 stay reserved.
    if (!frame_open || (flags & ~0x00FFFF3Fu)) fail("invalid response state/status");
    for (uint32_t i = 0; i < mask_capacity; ++i)
        if ((rxmask[i] & ~input_mask[i]) || txmask[i] != staged_mask[i]) fail("invalid response masks");
    uint32_t count = 0;
    for (uint32_t i = 0; i < lanes; ++i) if (bit(txmask, i)) ++count;
    for (uint32_t word : {magic, uint32_t(cycle), uint32_t(cycle >> 32), flags, mask_words, count}) write_word(word);
    for (uint32_t i = 0; i < mask_words; ++i) write_word(rxmask[i]);
    for (uint32_t lane = 0; lane < lanes; ++lane) if (bit(txmask, lane)) {
        write_word(lane);
        for (uint32_t j = 0; j < dw; ++j) write_word(outputs[lane * dw + j]);
    }
    frame_open = false;
}
