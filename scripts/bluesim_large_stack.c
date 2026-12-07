#include <pthread.h>
#include <stdio.h>
// Host-runtime workaround scoped to this test process through DYLD insertion.
static int prefetch_pthread_create(pthread_t *thread, const pthread_attr_t *attr,
                                  void *(*entry)(void *), void *arg) {
    if (attr) return pthread_create(thread, attr, entry, arg);
    pthread_attr_t large;
    int rc = pthread_attr_init(&large);
    if (rc) return rc;
    rc = pthread_attr_setstacksize(&large, 16UL * 1024UL * 1024UL);
    if (!rc) {
        fprintf(stderr, "BLUESIM_HOST_THREAD_STACK bytes=16777216\n");
        rc = pthread_create(thread, &large, entry, arg);
    }
    pthread_attr_destroy(&large);
    return rc;
}
__attribute__((used)) static struct { const void *replacement; const void *original; }
interpose_pthread_create __attribute__((section("__DATA,__interpose"))) = {
    (const void *)&prefetch_pthread_create, (const void *)&pthread_create
};
