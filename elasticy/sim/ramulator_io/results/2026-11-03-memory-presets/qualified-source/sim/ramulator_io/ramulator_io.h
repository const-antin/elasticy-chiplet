#pragma once
#include <cstdint>
// A handle denotes exactly one complete, independently clocked HBM stack.
extern "C" {
uint32_t ramio_create(uint32_t chiplet, uint64_t fabric_period_fs);
uint8_t ramio_send(uint32_t handle, uint32_t lane, uint64_t address, uint32_t tag, uint8_t valid=1);
void ramio_tick(uint32_t handle);
uint64_t ramio_pop(uint32_t handle, uint32_t lane);
uint64_t ramio_stat(uint32_t handle, uint32_t field);
void ramio_destroy(uint32_t handle);
}
