// A private model/kernel DSO exports only this small, versioned C ABI.
// Every instance is owned by one host worker for its entire lifetime.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include "bluesim_kernel_api.h"
#include "bs_model.h"

extern "C" void* new_MODEL_mkOperator();
void* native_files_create();
void native_files_select(void*);
void native_files_destroy(void*);

struct Frame {
    uint32_t opcode, input_mask, ready, accepted, output_mask, status;
    uint64_t cycle;
    uint32_t inputs[4][64], outputs[4][64];
};
struct Instance {
    tSimStateHdl sim = nullptr;
    Model* model = nullptr;
    void* files = nullptr;
    FILE* log = nullptr;
    std::string log_path, file_path, error;
    uint32_t config[512];
    Frame* frame = nullptr;
    uint64_t cycle = 0;
    bool ended = false;
    bool validated = false;
};
static thread_local Instance* active = nullptr;
const char* native_filename(const char* name) {
    if (!active->file_path.empty()) {
        if (strcmp(name, "0.hex")) throw std::runtime_error("unexpected local file slot");
        return active->file_path.c_str();
    }
    return name;
}
FILE* native_log() {
    if (!active->log) active->log = fopen(active->log_path.c_str(), "a");
    if (!active->log) throw std::runtime_error("cannot open operator log");
    return active->log;
}
static void close_log(Instance* p) {
    if (p->log) { fclose(p->log); p->log = nullptr; }
}
extern "C" uint64_t operator_begin(uint32_t bits, uint32_t cfg_bits) {
    if (!active || !active->frame || bits == 0 || bits > 2048 || cfg_bits == 0 || cfg_bits > 16384)
        throw std::runtime_error("invalid native operator ABI");
    if (!active->validated) {
        for (unsigned i = (cfg_bits+31)/32; i < 512; ++i)
            if (active->config[i]) throw std::runtime_error("configuration exceeds compiled ABI");
        active->validated = true;
    }
    auto& f = *active->frame;
    return f.opcode | (uint64_t(f.input_mask) << 8) | (uint64_t(f.ready) << 16);
}
extern "C" void operator_config(uint32_t* out) { memcpy(out, active->config, sizeof active->config); }
extern "C" void operator_input(uint32_t* out, uint32_t lane) {
    if (lane >= 4) throw std::runtime_error("invalid input lane");
    memcpy(out, active->frame->inputs[lane], 256);
}
extern "C" void operator_output(uint32_t lane, const uint32_t* in) {
    auto& f = *active->frame;
    if (lane >= 4 || (f.output_mask & (1u << lane))) throw std::runtime_error("duplicate output lane");
    memcpy(f.outputs[lane], in, 256); f.output_mask |= 1u << lane;
}
extern "C" void operator_end(uint64_t cycle, uint32_t accepted, uint32_t status) {
    auto& f = *active->frame;
    if (active->ended || cycle != active->cycle) throw std::runtime_error("native hardware/DAM clock drift");
    f.cycle = cycle; f.accepted = accepted; f.status = status; active->ended = true;
    // Yield after the complete timeslice, including register updates and combo
    // schedules. Returning directly from this BDPI call would stop too early.
    bk_schedule_ui_event(active->sim, bk_now(active->sim));
}
extern "C" uint32_t dam_memory_variant() { return 1; }
extern "C" uint32_t dam_pmu_sets_limit() { return 0; }

#define EXPORT extern "C" __attribute__((visibility("default")))
EXPORT uint32_t native_abi() { return 3; }
EXPORT void* native_create(const uint32_t* config, const char* log_path, const char* file_path, uint32_t mock_tensor_io) {
    auto* p = new Instance;
    active = p;
    p->log_path = log_path;
    p->file_path = file_path;
    memcpy(p->config, config, sizeof p->config);
    try {
        p->files = native_files_create();
        native_files_select(p->files);
        p->model = static_cast<Model*>(new_MODEL_mkOperator());
        p->sim = bk_init(p->model, true);
        if (!p->sim) throw std::runtime_error("native model initialization failed");
        if (mock_tensor_io) {
            bk_append_argument(p->sim, "mock-tensor-reads");
            bk_append_argument(p->sim, "mock-tensor-writes");
        }
    } catch (const std::exception& e) { p->error = e.what(); }
    close_log(p); active = nullptr;
    return p;
}
EXPORT const char* native_error(void* handle) { return static_cast<Instance*>(handle)->error.c_str(); }
EXPORT int native_step(void* handle, Frame* frame) {
    auto* p = static_cast<Instance*>(handle);
    if (!p->error.empty()) return -1;
    active = p; native_files_select(p->files); p->frame = frame; p->ended = false;
    frame->accepted = frame->output_mask = frame->status = 0;
    try {
        if (bk_finished(p->sim)) throw std::runtime_error("hardware finished before requested clock");
        if (bk_advance(p->sim, false) != BK_SUCCESS || !p->ended)
            throw std::runtime_error("hardware did not complete one clock");
        if (bk_exit_status(p->sim) != 0 || (bk_finished(p->sim) && frame->opcode != 2))
            throw std::runtime_error("hardware stopped unexpectedly; see operator log");
        if ((frame->accepted & ~frame->input_mask) || (frame->output_mask & ~frame->ready))
            throw std::runtime_error("hardware acknowledged unoffered input/output");
        ++p->cycle;
    } catch (const std::exception& e) { p->error = e.what(); }
    p->frame = nullptr; close_log(p); active = nullptr;
    return p->error.empty() ? 0 : -1;
}
EXPORT void native_destroy(void* handle) {
    auto* p = static_cast<Instance*>(handle);
    active = p; native_files_select(p->files);
    if (p->sim) bk_shutdown(p->sim);
    delete p->model;
    native_files_destroy(p->files);
    close_log(p); delete p; active = nullptr;
}
