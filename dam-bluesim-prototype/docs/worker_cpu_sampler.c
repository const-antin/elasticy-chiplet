#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <link.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

/* Linux x86-64 experiment. Sample each thread on its own CPU clock, avoiding
 * process-directed signals landing on the sleeping Tcl/main thread. No malloc,
 * symbol resolution, locks, or file IO in the signal handler. */
#define CAPACITY 262144u
struct sample { uint64_t pc; uint32_t tid; uint32_t pad; };
static struct sample samples[CAPACITY];
/* Optional, model-specific leaf-copy attribution. The caller supplies an ELF
 * symbol offset only after checking the exact assembly: no stack adjustment,
 * destination in RDI before +6 and in RAX thereafter. */
struct copy_sample { uint64_t caller; uint32_t words; uint32_t pad; };
static struct copy_sample copies[CAPACITY];
static uintptr_t copy_offset, copy_start;
static unsigned helper_enabled;
static uintptr_t ctor_offset = 0x18a4cd0, extract_offset = 0x18a8ba0;
static struct copy_sample helpers[CAPACITY];
struct cfa_row { unsigned offset, rsp_bytes; };
/* Exact node.so .eh_frame rules, return address at CFA-8. */
static const struct cfa_row ctor_cfa[] = {
 {0,8},{1,16},{2,24},{9,32},{0x2a,24},{0x2b,16},{0x2c,8},
 {0x30,32},{0x83,24},{0x84,16},{0x85,8},{0x90,32}};
static const struct cfa_row extract_cfa[] = {
 {0,8},{2,16},{0xf,24},{0x1a,32},{0x26,40},{0x27,48},{0x28,56},
 {0x2c,80},{0x14c,56},{0x14d,48},{0x14e,40},{0x150,32},
 {0x152,24},{0x154,16},{0x156,8},{0x160,80}};
static uintptr_t helper_caller(uintptr_t pc, uintptr_t rsp,
                              const struct cfa_row *rows, unsigned n) {
    unsigned i = 0;
    while (i + 1 < n && rows[i+1].offset <= pc) ++i;
    return *(const uintptr_t *)(rsp + rows[i].rsp_bytes - 8);
}
static int locate_model(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size; (void)data;
    const char *base = strrchr(info->dlpi_name, '/');
    if (base && !strcmp(base + 1, "node.so")) {
        __atomic_store_n(&copy_start, info->dlpi_addr + copy_offset, __ATOMIC_RELEASE);
        return 1;
    }
    return 0;
}
static unsigned count, enabled, timer_count;
static unsigned interval_us = 1000;
static char directory[2048];
static __thread unsigned thread_id;
static __thread timer_t cpu_timer;
static __thread int has_timer;

static void handler(int sig, siginfo_t *info, void *raw) {
    (void)sig; (void)info;
    if (!__atomic_load_n(&enabled, __ATOMIC_RELAXED)) return;
    unsigned i = __atomic_fetch_add(&count, 1u, __ATOMIC_RELAXED);
    if (i >= CAPACITY) return;
    ucontext_t *context = raw;
    samples[i].tid = thread_id;
    uintptr_t pc = context->uc_mcontext.gregs[REG_RIP];
    uintptr_t begin = __atomic_load_n(&copy_start, __ATOMIC_ACQUIRE);
    if (begin && pc >= begin && pc < begin + 0x2a) {
        uintptr_t dst = context->uc_mcontext.gregs[pc < begin + 6 ? REG_RDI : REG_RAX];
        copies[i].caller = *(const uintptr_t *)context->uc_mcontext.gregs[REG_RSP];
        copies[i].words = *(const uint32_t *)(dst + 4);
    }
    if (begin && helper_enabled) {
        uintptr_t relative = pc - (begin - copy_offset);
        uintptr_t rsp = context->uc_mcontext.gregs[REG_RSP];
        if (relative >= ctor_offset && relative < ctor_offset + 0xf3) {
            helpers[i].caller = helper_caller(relative-ctor_offset, rsp, ctor_cfa, sizeof(ctor_cfa)/sizeof(*ctor_cfa));
            helpers[i].words = 2;
        } else if (relative >= extract_offset && relative < extract_offset + 0x1da) {
            helpers[i].caller = helper_caller(relative-extract_offset, rsp, extract_cfa, sizeof(extract_cfa)/sizeof(*extract_cfa));
            helpers[i].words = 1;
        }
    }
    __atomic_store_n(&samples[i].pc, (uint64_t)context->uc_mcontext.gregs[REG_RIP], __ATOMIC_RELEASE);
}

static void start_timer(void) {
    if (!enabled) return;
    if (copy_offset) dl_iterate_phdr(locate_model, NULL);
    thread_id = (unsigned)syscall(SYS_gettid);
    struct sigevent ev = {0};
    ev.sigev_notify = SIGEV_THREAD_ID;
    ev.sigev_signo = SIGPROF;
    ev._sigev_un._tid = thread_id;
    if (timer_create(CLOCK_THREAD_CPUTIME_ID, &ev, &cpu_timer)) {
        perror("CPU_SAMPLER timer_create"); _exit(92);
    }
    struct itimerspec spec = {0};
    spec.it_interval.tv_sec = interval_us / 1000000;
    spec.it_interval.tv_nsec = (interval_us % 1000000) * 1000;
    spec.it_value = spec.it_interval;
    if (timer_settime(cpu_timer, 0, &spec, NULL)) {
        perror("CPU_SAMPLER timer_settime"); _exit(93);
    }
    has_timer = 1;
    __atomic_fetch_add(&timer_count, 1u, __ATOMIC_RELAXED);
}

struct start_info { void *(*function)(void *); void *argument; };
static void *thread_start(void *raw) {
    struct start_info info = *(struct start_info *)raw;
    free(raw);
    start_timer();
    void *result = info.function(info.argument);
    if (has_timer) timer_delete(cpu_timer);
    return result;
}

int pthread_create(pthread_t *thread, const pthread_attr_t *attr,
                   void *(*function)(void *), void *argument) {
    typedef int (*create_fn)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
    create_fn real = (create_fn)dlsym(RTLD_NEXT, "pthread_create");
    if (!enabled) return real(thread, attr, function, argument);
    struct start_info *info = malloc(sizeof(*info));
    if (!info) _exit(94);
    *info = (struct start_info){function, argument};
    int rc = real(thread, attr, thread_start, info);
    if (rc) free(info);
    return rc;
}

__attribute__((constructor)) static void initialize(void) {
    const char *dest = getenv("WORKER_CPU_PROFILE_DIR");
    char executable[2048];
    ssize_t n = readlink("/proc/self/exe", executable, sizeof(executable)-1);
    if (!dest || !getenv("DAM_NODE_SOCKET") || n <= 0) return;
    executable[n] = 0;
    if (!strstr(executable, "bluetcl")) return;
    if (strlen(dest) >= sizeof(directory)) _exit(95);
    strcpy(directory, dest);
    const char *value = getenv("WORKER_CPU_PROFILE_US");
    if (value) interval_us = (unsigned)strtoul(value, NULL, 10);
    if (interval_us < 100 || interval_us > 1000000) _exit(96);
    struct sigaction action = {0};
    action.sa_sigaction = handler;
    action.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGPROF, &action, NULL)) _exit(97);
    const char *offset = getenv("WORKER_CPU_COPY_OFFSET");
    if (offset) copy_offset = strtoull(offset, NULL, 0);
    helper_enabled = getenv("WORKER_CPU_HELPERS") != NULL;
    const char *ctor = getenv("WORKER_CPU_CTOR_OFFSET");
    const char *extract = getenv("WORKER_CPU_EXTRACT_OFFSET");
    if (ctor) ctor_offset = strtoull(ctor, NULL, 0);
    if (extract) extract_offset = strtoull(extract, NULL, 0);
    enabled = 1;
    start_timer();
}

__attribute__((destructor)) static void finish(void) {
    if (!enabled) return;
    __atomic_store_n(&enabled, 0u, __ATOMIC_RELAXED);
    if (has_timer) timer_delete(cpu_timer);
    unsigned total = __atomic_load_n(&count, __ATOMIC_RELAXED);
    unsigned stored = total < CAPACITY ? total : CAPACITY;
    char path[2300];
    snprintf(path, sizeof(path), "%s/%d.samples", directory, getpid());
    FILE *out = fopen(path, "wb");
    if (!out) _exit(98);
    uint32_t header[4] = {0x43505531, interval_us, stored, timer_count};
    fwrite(header, sizeof(header), 1, out);
    fwrite(samples, sizeof(struct sample), stored, out);
    fclose(out);
    if (copy_offset) {
        snprintf(path, sizeof(path), "%s/%d.copies", directory, getpid());
        out = fopen(path, "wb");
        if (!out) _exit(98);
        fwrite(copies, sizeof(struct copy_sample), stored, out);
        fclose(out);
    }
    if (helper_enabled) {
        snprintf(path, sizeof(path), "%s/%d.helpers", directory, getpid());
        out = fopen(path, "wb");
        if (!out) _exit(98);
        fwrite(helpers, sizeof(struct copy_sample), stored, out);
        fclose(out);
    }
    snprintf(path, sizeof(path), "%s/%d.maps", directory, getpid());
    FILE *maps = fopen("/proc/self/maps", "r");
    out = fopen(path, "w");
    if (!maps || !out) _exit(99);
    char buffer[8192];
    size_t bytes;
    while ((bytes = fread(buffer, 1, sizeof(buffer), maps))) fwrite(buffer, 1, bytes, out);
    fclose(maps); fclose(out);
    fprintf(stderr, "CPU_SAMPLER samples=%u overflow=%u timers=%u interval_us=%u\n",
            stored, total-stored, timer_count, interval_us);
}
