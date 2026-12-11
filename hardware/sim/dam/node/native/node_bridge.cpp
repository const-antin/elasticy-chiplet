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
#include <string>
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
// First lane index that carries cache traffic rather than mesh traffic. Seam
// lanes sit above every plane, so the plane-derived payload width does not
// describe them.
uint32_t seam_base = 0;
uint32_t protocol_version = 0, plane_lanes = 0;
// v5/v6 describe the transport in nine words; v7 appends the spill slice
// width/height. Spill lanes follow the transport planes from spill_base.
uint32_t descriptor[11]{}, descriptor_words = 0, spill_base = max_lanes;
// Off-chip credit is arbitrated chip-wide by the driver (GH #49): one word of
// grants per step, low 8 bits reads and next 8 writes, handed to the model in
// the begin frame's reserved slot. Wants come back in spare status bits.
uint32_t offchip_grants = 0;
uint32_t input_mask[mask_capacity]{}, ready_mask[mask_capacity]{}, staged_mask[mask_capacity]{};
bool frame_open = false, location_seen = false, start_seen = false, statistics_seen = false;
uint32_t frame_opcode = 0;
uint64_t location = 0, scheduler_corner = 0, spill_origin = 0;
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
uint32_t lane_bits(uint32_t lane) {
    if (protocol_version < 5) return 1086;
    // Spill payloads and cache seam beats are bounded only by the envelope;
    // the hello has no widths for them.
    if (lane >= spill_base || (seam_base && lane >= seam_base)) return dw * 32;
    const uint32_t plane = lane / plane_lanes;
    if (plane == 0) return descriptor[1];
    if (descriptor[0] == 1 && plane == 4) return descriptor[3] + 3;
    return descriptor[2];
}
void validate_payload(const uint32_t* payload, uint32_t lane) {
    const uint32_t bits = lane_bits(lane);
    const uint32_t used_words = (bits + 31) / 32;
    if ((bits % 32 && (payload[used_words - 1] >> (bits % 32))) != 0)
        fail("lane padding is nonzero");
    for (uint32_t word = used_words; word < dw; ++word)
        if (payload[word]) fail("lane padding is nonzero");
}
// extra_lanes are lanes the node has beyond its mesh edges -- the cache
// backend's request/response pair to the shared L2. The node reports them
// rather than the bridge inferring them, because only the node knows whether
// it was built with the cache backend. The hello already carries the total, so
// the wire format is unchanged and no protocol version moves.
void connect_socket(uint32_t version, uint32_t data_words, uint32_t config_words,
                    uint32_t width, uint32_t height, const uint32_t* fields,
                    uint32_t extra_lanes) {
    if (config_words == 0 || config_words > 4096 || width < 1 || width > 64 ||
        height < 1 || height > 64) fail("invalid geometry/vector size");
    plane_lanes = 2 * (width + height);
    if (version == 3 || version == 4) {
        if (data_words != 34) fail("invalid geometry/vector size");
        lanes = 2 * plane_lanes;
    } else if (version >= 5 && version <= 9 && fields) {
        const uint32_t mode = fields[0], data_bits = fields[1], control_bits = fields[2];
        const uint32_t vcs = fields[3], depth = fields[4], control_depth = fields[5];
        const uint32_t skid = fields[6], grid_x = fields[7], grid_y = fields[8];
        const uint32_t spill_w = version >= 7 ? fields[9] : 0, spill_h = version >= 7 ? fields[10] : 0;
        if ((spill_w == 0) != (spill_h == 0) || spill_w > 64 || spill_h > 64)
            fail("invalid spill slice");
        if (mode > 1 || data_words == 0 || data_words > 4096 || data_bits == 0 ||
            control_bits == 0 || data_bits > data_words * 32 || control_bits > data_words * 32 ||
            grid_x == 0 || grid_y == 0 || grid_x > 64 || grid_y > 64)
            fail("invalid transport descriptor");
        if ((mode == 0 && (vcs || depth || control_depth || skid)) ||
            (mode == 1 && (vcs < 2 || vcs > 32 || depth == 0 || control_depth < 2 || skid < vcs || skid % vcs != 0)))
            fail("invalid transport capacities");
        const uint32_t feedback_bits = mode == 1 ? vcs + 3 : 0;
        const uint32_t maximum = data_bits > control_bits ?
            (data_bits > feedback_bits ? data_bits : feedback_bits) :
            (control_bits > feedback_bits ? control_bits : feedback_bits);
        // v7+ envelopes use a fixed shared WireBits across grid sizes, spill lanes, and wide-credit lanes.
        if (data_words < (maximum + 31) / 32) fail("truncated data envelope");
        if (data_words != (maximum + 31) / 32 && version < 7) fail("nonminimal data envelope");
        lanes = (mode == 1 ? 5 : 2) * plane_lanes;
        if (spill_w) { spill_base = lanes; lanes += (version >= 9 ? 14 : 12) * (spill_w + spill_h); }
        // Cache seam lanes follow every plane, spill included.
        if (extra_lanes) { seam_base = lanes; lanes += extra_lanes; }
        descriptor_words = version >= 7 ? 11 : 9;
        std::memcpy(descriptor, fields, descriptor_words * sizeof(uint32_t));
    } else fail("unsupported node protocol version");
    if (lanes > max_lanes) fail("lane capacity exceeded");
    mask_words = (lanes + 31) / 32;
    protocol_version = version; dw = data_words; cw = config_words; grid_w = width; grid_h = height;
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
    for (uint32_t word : {magic, version, lanes, dw, cw, width, height}) write_word(word);
    for (uint32_t i = 0; i < descriptor_words; ++i) write_word(descriptor[i]);
}
}
void begin(uint32_t* result, uint32_t version, uint32_t data_words, uint32_t config_words,
           uint32_t width, uint32_t height, const uint32_t* fields, uint32_t extra_lanes = 0) {
    if (socket_fd < 0) {
#ifdef __APPLE__
        std::fprintf(stderr, "DAM_NODE_STACK bytes=%zu\n", pthread_get_stacksize_np(pthread_self()));
#endif
        wall_start_ns = clock_ns(CLOCK_MONOTONIC);
        cpu_start_ns = clock_ns(CLOCK_PROCESS_CPUTIME_ID);
        connect_socket(version, data_words, config_words, width, height, fields, extra_lanes);
    }
    if (frame_open || protocol_version != version || dw != data_words || cw != config_words ||
        grid_w != width || grid_h != height ||
        (version >= 5 && std::memcmp(descriptor, fields, descriptor_words * sizeof(uint32_t)) != 0))
        fail("invalid begin sequence/geometry/descriptor");
    uint32_t opcode = read_word(), count = read_word(), input_count = read_word(), masks = read_word();
    // v6 added the chip-wide off-chip grants word to every request header,
    // shutdown included; omitting it would desynchronise the frame.
    if (version >= 6) {
        offchip_grants = read_word();
        if (offchip_grants & 0xFFFF0000u) fail("off-chip grants exceed the published eight-client ABI");
    }
    // v8 adds opcode 5: print the final statistics once, after the run.
    if (opcode > (version >= 8 ? 5u : 4u) || masks != mask_words || input_count > lanes ||
        count != (opcode == 1 ? cw : opcode == 4 ? (version == 3 ? 2u : version >= 7 ? 7u : 4u) : 0u))
        fail("invalid request header");
    std::memset(ready_mask, 0, sizeof(ready_mask));
    for (uint32_t i = 0; i < mask_words; ++i) ready_mask[i] = read_word();
    for (uint32_t i = lanes; i < max_lanes; ++i) if (bit(ready_mask, i)) fail("ready mask padding is nonzero");
    if (opcode != 0 && input_count) fail("inputs require step opcode");
    if (opcode == 3) {
        for (auto word : ready_mask) if (word) fail("shutdown ready mask must be zero");
        report_timing(); ::close(socket_fd); socket_fd = -1; std::exit(0);
    }
    if (statistics_seen) fail("command after final statistics");
    if ((!location_seen && opcode != 4) || (location_seen && opcode == 4)) fail("location must be exactly the first frame");
    if (opcode == 4) {
        for (auto word : ready_mask) if (word) fail("location request must have zero ready mask");
        uint64_t x = read_word(), y = read_word();
        // v9 designs may use seven-bit global coordinates. The hardware
        // independently checks its compiled per-axis extent on relocation.
        const uint64_t coordinate_capacity = version >= 9 ? 128 : 64;
        if (x + grid_w > coordinate_capacity || y + grid_h > coordinate_capacity)
            fail("location exceeds coordinate capacity");
        uint64_t corner_x = version == 3 ? x : read_word();
        uint64_t corner_y = version == 3 ? y : read_word();
        if (corner_x > x || corner_y > y) fail("scheduler corner exceeds node origin");
        scheduler_corner = corner_x | (corner_y << 32);
        location = x | (y << 32);
        if (version >= 7) {
            // Spill slice origin in the chip's neighbor grid, then the present
            // neighbours: bit 0 left, 1 right, 2 top, 3 bottom.
            uint64_t spill_x = read_word(), spill_y = read_word(), peers = read_word();
            if (spill_x > 0xFFFF || spill_y > 0xFFFF || peers > 0xF ||
                (spill_base == max_lanes && (spill_x || spill_y || peers)))
                fail("invalid spill placement");
            spill_origin = spill_x | (spill_y << 16) | (peers << 32);
        }
        location_seen = true;
    } else {
        if (start_seen && (opcode == 1 || opcode == 2)) fail("configuration/start after start");
        if (opcode == 5) {
            if (!start_seen || offchip_grants) fail("final statistics require a started node and zero grants");
            for (auto word : ready_mask) if (word) fail("final statistics ready mask must be zero");
            statistics_seen = true;
        }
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
        validate_payload(inputs.data() + lane * dw, lane);
    }
    // Fixed wide BDPI result: u32 opcode, reserved, 32 input words, 32 ready words.
    result[0] = opcode; result[1] = offchip_grants;
    std::memcpy(result + 2, input_mask, sizeof(input_mask));
    std::memcpy(result + 34, ready_mask, sizeof(ready_mask));
    frame_open = true;
}
extern "C" void node_begin(uint32_t* result, uint32_t data_words, uint32_t config_words,
                            uint32_t width, uint32_t height) {
    begin(result, 4, data_words, config_words, width, height, nullptr);
}
extern "C" void node_begin_v5(uint32_t* result, uint32_t data_words, uint32_t config_words,
                               uint32_t width, uint32_t height, uint32_t transport_mode,
                               uint32_t data_bits, uint32_t control_bits, uint32_t data_vcs,
                               uint32_t data_depth, uint32_t control_depth, uint32_t skid_slots,
                               uint32_t grid_x, uint32_t grid_y) {
    const uint32_t fields[9] = {transport_mode, data_bits, control_bits, data_vcs, data_depth,
                                 control_depth, skid_slots, grid_x, grid_y};
    begin(result, 5, data_words, config_words, width, height, fields);
}
// v6 is v5 plus the off-chip grants word (GH #49). Kept as its own entry point
// so the v5 harnesses keep exercising the older frame.
extern "C" void node_begin_v6(uint32_t* result, uint32_t data_words, uint32_t config_words,
                               uint32_t width, uint32_t height, uint32_t transport_mode,
                               uint32_t data_bits, uint32_t control_bits, uint32_t data_vcs,
                               uint32_t data_depth, uint32_t control_depth, uint32_t skid_slots,
                               uint32_t grid_x, uint32_t grid_y, uint32_t extra_lanes) {
    const uint32_t fields[9] = {transport_mode, data_bits, control_bits, data_vcs, data_depth,
                                 control_depth, skid_slots, grid_x, grid_y};
    begin(result, 6, data_words, config_words, width, height, fields, extra_lanes);
}
// v7 is v6 plus the spill slice, which appends spill lanes after the
// transport planes and the spill origin to the location frame.
extern "C" void node_begin_v7(uint32_t* result, uint32_t data_words, uint32_t config_words,
                               uint32_t width, uint32_t height, uint32_t transport_mode,
                               uint32_t data_bits, uint32_t control_bits, uint32_t data_vcs,
                               uint32_t data_depth, uint32_t control_depth, uint32_t skid_slots,
                               uint32_t grid_x, uint32_t grid_y, uint32_t spill_width,
                               uint32_t spill_height) {
    const uint32_t fields[11] = {transport_mode, data_bits, control_bits, data_vcs, data_depth,
                                  control_depth, skid_slots, grid_x, grid_y, spill_width, spill_height};
    begin(result, 7, data_words, config_words, width, height, fields);
}
// v8 is v7 plus opcode 5, which prints the final statistics after the run.
// extra_lanes are cache seam lanes past the spill planes (cache backend only);
// the hello's lane count already carries them, so the frame does not change.
extern "C" void node_begin_v8(uint32_t* result, uint32_t data_words, uint32_t config_words,
                               uint32_t width, uint32_t height, uint32_t transport_mode,
                               uint32_t data_bits, uint32_t control_bits, uint32_t data_vcs,
                               uint32_t data_depth, uint32_t control_depth, uint32_t skid_slots,
                               uint32_t grid_x, uint32_t grid_y, uint32_t spill_width,
                               uint32_t spill_height, uint32_t extra_lanes) {
    const uint32_t fields[11] = {transport_mode, data_bits, control_bits, data_vcs, data_depth,
                                  control_depth, skid_slots, grid_x, grid_y, spill_width, spill_height};
    begin(result, 8, data_words, config_words, width, height, fields, extra_lanes);
}
extern "C" void node_begin_v9(uint32_t* result, uint32_t data_words, uint32_t config_words,
                               uint32_t width, uint32_t height, uint32_t transport_mode,
                               uint32_t data_bits, uint32_t control_bits, uint32_t data_vcs,
                               uint32_t data_depth, uint32_t control_depth, uint32_t skid_slots,
                               uint32_t grid_x, uint32_t grid_y, uint32_t spill_width,
                               uint32_t spill_height, uint32_t extra_lanes) {
    const uint32_t fields[11] = {transport_mode, data_bits, control_bits, data_vcs, data_depth,
                                  control_depth, skid_slots, grid_x, grid_y, spill_width, spill_height};
    begin(result, 9, data_words, config_words, width, height, fields, extra_lanes);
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
extern "C" uint64_t node_spill_origin() {
    if (!frame_open || frame_opcode != 4) fail("spill origin outside location frame");
    return spill_origin;
}
extern "C" void node_output(uint32_t lane, const uint32_t* data) {
    if (!frame_open || lane >= lanes || !bit(ready_mask, lane) || bit(staged_mask, lane)) fail("invalid/duplicate output write");
    validate_payload(data, lane);
    set_bit(staged_mask, lane);
    std::memcpy(outputs.data() + lane * dw, data, dw * sizeof(uint32_t));
}
extern "C" void node_end(uint64_t cycle, uint32_t flags, const uint32_t* rxmask, const uint32_t* txmask) {
    // From v6, bits 8..23 carry this node's off-chip wants; 6..7 and 24..31
    // stay reserved. Earlier peers must leave everything above bit 5 clear.
    // v8 acknowledges the final statistics command in bit 6; v6 put
    // off-chip wants in 8..23; earlier peers leave everything above bit 5 clear.
    if (!frame_open || (flags & (protocol_version >= 8 ? ~0x00FFFF7Fu : protocol_version >= 6 ? ~0x00FFFF3Fu : ~63u)) ||
        (protocol_version >= 8 && ((flags & 64u) != 0) != (frame_opcode == 5)))
        fail("invalid response state/status");
    // Credit-backed hybrid lanes must be accepted; spill and cache seam lanes
    // may refuse. A node without a spill slice (the L2 node) has only seams.
    const uint32_t refusable = seam_base && seam_base < spill_base ? seam_base : spill_base;
    if (protocol_version >= 5 && descriptor[0] == 1)
        for (uint32_t lane = 0; lane < lanes && lane < refusable; ++lane)
            if (bit(rxmask, lane) != bit(input_mask, lane)) fail("hybrid input was not acknowledged");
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

// Memory-system experiment knobs, read by each PMU once at reset. They are
// run-time settings so one model per node class covers every variant and
// capacity; the driver's environment reaches every node process.
extern "C" uint32_t dam_memory_variant() {
    const char* v = std::getenv("DAM_MEMORY_VARIANT");
    if (!v || !*v || !std::strcmp(v, "full")) return 0;
    if (!std::strcmp(v, "local")) return 1;
    if (!std::strcmp(v, "distributed")) return 2;
    fail("DAM_MEMORY_VARIANT must be full, local or distributed");
    return 0;
}
extern "C" uint32_t dam_pmu_sets_limit() {
    const char* v = std::getenv("DAM_PMU_SETS");
    if (!v || !*v) return 0;
    char* end = nullptr;
    unsigned long sets = std::strtoul(v, &end, 10);
    if (*end || sets == 0 || sets > 0xFFFF) fail("DAM_PMU_SETS must be a positive set count");
    return static_cast<uint32_t>(sets);
}
// Cache-backend limits, read by every L1 and the shared L2 once at reset:
// DAM_CACHE_L1_PERCENT of each endpoint's DAM_PMU_SETS capacity stays in its
// private L1 and the rest is pooled in the L2; DAM_CACHE_HINTS=off ignores the
// hardware's deallocation hints (a plain writeback cache).
extern "C" uint32_t dam_cache_l1_percent() {
    const char* v = std::getenv("DAM_CACHE_L1_PERCENT");
    if (!v || !*v) return 50;
    for (uint32_t p : {25u, 50u, 75u, 100u})
        if (std::to_string(p) == v) return p;
    fail("DAM_CACHE_L1_PERCENT must be 25, 50, 75 or 100");
    return 0;
}
extern "C" uint32_t dam_cache_hints() {
    const char* v = std::getenv("DAM_CACHE_HINTS");
    if (!v || !*v || !std::strcmp(v, "on")) return 1;
    if (!std::strcmp(v, "off")) return 0;
    fail("DAM_CACHE_HINTS must be on or off");
    return 1;
}

#ifdef DAM_BLUESIM_FILE_PATHS
// Use the same Bluesim file registry as $fopen/$fgetc/$fclose. Building the
// decimal filename on the host avoids a huge elaborated string case table.
extern uint32_t dollar_fopen(const char*, const std::string*, const std::string*);
extern "C" uint32_t dam_file_open(uint32_t id, uint8_t mode) {
    if (id > INT32_MAX || mode > 2) return 0;
    const std::string path = std::to_string(id) + ".hex";
    const std::string access = mode == 0 ? "r" : mode == 1 ? "r+" : "w+";
    return dollar_fopen("", &path, &access);
}
#endif
