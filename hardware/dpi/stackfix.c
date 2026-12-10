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

int pthread_create(pthread_t *thread, const pthread_attr_t *attr,
                   void *(*start_routine)(void *), void *arg)
{
    typedef int (*real_pthread_create_t)(pthread_t *, const pthread_attr_t *,
                                        void *(*)(void *), void *);
    static real_pthread_create_t real_fn = NULL;
    if (!real_fn)
        real_fn = (real_pthread_create_t)dlsym(RTLD_NEXT, "pthread_create");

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
