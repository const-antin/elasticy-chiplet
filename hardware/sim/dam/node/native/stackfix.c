// Prototype-local adaptation of hardware/dpi/stackfix.c; upstream is unchanged.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <pthread.h>
#include <dlfcn.h>
#include <stdio.h>

/*
 * Interpose pthread_create to increase worker thread stack sizes.
 * Bluesim uses a default (512KB) which overflows on large designs.
 * This bumps it to 64MB.
 */
#define MIN_STACK_SIZE (64 * 1024 * 1024)

#ifdef __APPLE__
#define STACKFIX_CREATE stackfix_pthread_create
#else
#define STACKFIX_CREATE pthread_create
#endif

int STACKFIX_CREATE(pthread_t *thread, const pthread_attr_t *attr,
                   void *(*start_routine)(void *), void *arg)
{
    typedef int (*real_pthread_create_t)(pthread_t *, const pthread_attr_t *,
                                        void *(*)(void *), void *);
#ifdef __APPLE__
    // dyld leaves references from the interposing image bound to the original.
    real_pthread_create_t real_fn = pthread_create;
#else
    static real_pthread_create_t real_fn = NULL;
    if (!real_fn)
        real_fn = (real_pthread_create_t)dlsym(RTLD_NEXT, "pthread_create");
#endif

    pthread_attr_t fixed;
    int need_destroy = 0;

    if (attr) {
        fixed = *attr;
    } else {
        pthread_attr_init(&fixed);
        need_destroy = 1;
    }

    size_t cur;
    pthread_attr_getstacksize(&fixed, &cur);
    if (cur < MIN_STACK_SIZE)
        pthread_attr_setstacksize(&fixed, MIN_STACK_SIZE);

    int ret = real_fn(thread, &fixed, start_routine, arg);

    if (need_destroy)
        pthread_attr_destroy(&fixed);

    return ret;
}

#ifdef __APPLE__
// Mach-O needs explicit dyld interposition; exporting pthread_create alone does
// not override two-level namespace bindings on current macOS.
__attribute__((used, section("__DATA,__interpose")))
static const struct {
    const void *replacement;
    const void *replacee;
} stackfix_interpose = {
    (const void *)&stackfix_pthread_create,
    (const void *)&pthread_create
};
#endif
