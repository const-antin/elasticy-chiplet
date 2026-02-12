# Makefile (multi-test)
CC=clang
CFLAGS=-O2 -std=c11 -Wall -Wextra -Wno-unused-parameter -g
LDFLAGS=
LIBS=

# Common source files (in current directory)
COMMON_SRCS=pmu.c grid.c policy_rr_firstfree.c off_chip.c token_counter.c
COMMON_OBJS=$(COMMON_SRCS:.c=.o)
COMMON_HDRS=pmu.h types.h fifo.h policy.h policy_rr_firstfree.h off_chip.h token_counter.h

# Test files (in testing subdirectory)
TEST_SRC_DIR=testing
TEST_OUT_DIR=testing
TEST_SRCS=$(wildcard $(TEST_SRC_DIR)/*.c)
TEST_NAMES=$(basename $(notdir $(TEST_SRCS)))
TEST_TARGETS=$(addprefix $(TEST_OUT_DIR)/, $(TEST_NAMES))

# Default target - build all tests
all: $(TEST_TARGETS)

# Create output directory if it doesn't exist
$(TEST_OUT_DIR):
	mkdir -p $(TEST_OUT_DIR)

# Pattern rule for test executables in output directory
$(TEST_OUT_DIR)/%: $(TEST_SRC_DIR)/%.c $(COMMON_OBJS) | $(TEST_OUT_DIR)
	$(CC) $(CFLAGS) -o $@ $< $(COMMON_OBJS) $(LDFLAGS) $(LIBS)

# Common object files
%.o: %.c $(COMMON_HDRS)
	$(CC) $(CFLAGS) -c $<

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
	rm -r -f *.o $(TESTS) *.dSYM
	find ../../build -name "*.o" -path "*/C_PMU/*" -delete 2>/dev/null || true
