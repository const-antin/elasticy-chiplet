#include <stdlib.h>
#include <stdio.h>

// Tiny BDPI helper for tests: terminate the simulator process with an OS exit code.
//
// Rationale: in some Bluesim configurations, $fatal does not propagate as a non-zero
// process exit code, so external test runners can't reliably detect failure.
void test_failure() { 
    fprintf(stderr, "TEST FAILED: Exiting with code -1\n");
    exit(-1); 
}

void test_success() {
    fprintf(stderr, "TEST SUCCESS: Exiting with code 0\n");
    exit(0);
}

void test_failure_with_code(int code) {
    fprintf(stderr, "TEST FAILED: Exiting with code %d\n", code);
    exit(code);
}