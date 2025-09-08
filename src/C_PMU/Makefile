# Makefile (multi-test)
CC=clang
CFLAGS=-O2 -std=c11 -Wall -Wextra -Wno-unused-parameter -g
LDFLAGS=
LIBS=

# Common (no main)
COMMON_OBJS=pmu.o grid.o policy_rr_firstfree.o
COMMON_HDRS=pmu.h types.h fifo.h policy.h policy_rr_firstfree.h

# Tests (each has its own main)
TESTS=test_pmu_grid test_pmu_grid2

all: $(TESTS)

# Link one exe per test
$(TESTS): %: %.o $(COMMON_OBJS)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS) $(LIBS)

# Common objs
pmu.o: pmu.c $(COMMON_HDRS)
	$(CC) $(CFLAGS) -c $<
grid.o: grid.c $(COMMON_HDRS)
	$(CC) $(CFLAGS) -c $<
policy_rr_firstfree.o: policy_rr_firstfree.c policy_rr_firstfree.h policy.h
	$(CC) $(CFLAGS) -c $<

# Test objs
test_pmu_grid.o: test_pmu_grid.c $(COMMON_HDRS)
	$(CC) $(CFLAGS) -c $<
test_pmu_grid2.o: test_pmu_grid2.c $(COMMON_HDRS)
	$(CC) $(CFLAGS) -c $<

# Convenience: run a chosen test: make run TEST=test_pmu_grid2
.PHONY: run clean
run: $(TEST)
	./$(TEST)
clean:
	rm -f *.o $(TESTS) *.dSYM
