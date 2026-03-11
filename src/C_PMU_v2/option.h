// option.h -- generic Option type for C
#pragma once
#include <stdbool.h>

#define DEFINE_OPTION(T, Name) \
    typedef struct { bool valid; T value; } Name;

#define SOME(OptName, val)  ((OptName){ .valid = true,  .value = (val) })
#define NONE(OptName)       ((OptName){ .valid = false })
#define IS_SOME(opt)        ((opt).valid)
#define IS_NONE(opt)        (!(opt).valid)
#define UNWRAP(opt)         ((opt).value)
