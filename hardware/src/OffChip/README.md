# OffChip — Off-Chip Memory Interface

## Purpose

This directory implements the off-chip DRAM memory interface for Elasticy. The **actively used** component is the credit-based bandwidth shaper (`OffChipCredit`), which gates off-chip read/write access across all PMU and IO requestors using token-bucket arbitration. The Ramulator2 files (`RamulatorInterface`, `RamulatorFIFO`, `RamulatorArbiter`) are legacy infrastructure that is **not currently used** in the system — off-chip access is modeled purely through the credit-gating mechanism.

## Key Concepts

- **Credit-based flow control (active)** — Off-chip bandwidth is a shared, finite resource. Token-bucket arbiters (`OffChipCredit`) meter read and write bandwidth across all requestors, granting access via round-robin arbitration each cycle. This is the only off-chip mechanism wired into `ModernHeteroSystem`.
- **Ramulator2 BDPI bridge (not in use)** — A cycle-accurate DRAM timing model in C++ (Ramulator2), callable via `import "BDPI"` foreign-function imports. A compile-time flag `USE_RAMULATOR` can toggle it. Currently not instantiated in the system.
- **Response reordering (not in use)** — `RamulatorFIFO` maintains a reorder window to restore strict FIFO ordering from out-of-order Ramulator responses. Part of the Ramulator stack, not currently wired.
- **Multi-port arbitration (not in use)** — `RamulatorArbiter` multiplexes N logical ports onto a single Ramulator instance. Part of the Ramulator stack, not currently wired.

## File Inventory

| File | Description |
|------|-------------|
| `OffChipCredit.bsv` | **(Active)** Global bandwidth shaper with separate read and write token buckets. Provides two interface styles: **Hub** (`OffChipCreditHubIfc`) — a centralized arbiter that scans all clients round-robin each cycle, writing per-slot grant registers; and **Try** (`OffChipCreditTryIfc`) — a legacy at-most-one-winner-per-cycle interface. Both support configurable refill rate, bucket capacity, per-client cost functions, and bypass modules for unconstrained testing. |
| `RamulatorInterface.bsv` | **(Not in use)** Lowest-level DRAM bridge. Imports Ramulator2 C++ functions via BDPI, manages initialization, per-cycle ticking, request submission (with retry on DRAM-busy), and response draining. Includes a zero-latency bypass mode (`USE_RAMULATOR == 0`). |
| `RamulatorFIFO.bsv` | **(Not in use)** Reorder buffer that wraps `RamulatorInterface`. Tracks in-flight requests in issue order and uses a tag-indexed window (`RAMULATOR_REORDER_WINDOW_SIZE = 64`) to reassemble out-of-order Ramulator responses back into FIFO order. |
| `RamulatorArbiter.bsv` | **(Not in use)** Multi-port arbiter. Multiplexes N requestor ports onto a single `RamulatorFIFO` instance. Uses round-robin port selection, encodes the 8-bit port ID in the upper address bits, and demultiplexes responses back to per-port output FIFOs. |
| `FileReader.bsv` | **(Not in use)** Simulation utility that streams data from a hex file through the Ramulator arbiter. Referenced only from the legacy `Operation.bsv` `mkTileReader`. |

## Key Interfaces

| Interface | Defined In | Description |
|-----------|-----------|-------------|
| `Ramulator_IFC` | `RamulatorInterface.bsv` | `send_request(addr, is_write)` / `get_response()` — byte-addressed DRAM read/write with blocking guards on initialization. |
| `RamulatorFIFO_IFC` | `RamulatorFIFO.bsv` | Same send/get signature as `Ramulator_IFC` but guarantees FIFO-ordered responses. |
| `RamulatorArbiterIO` | `RamulatorArbiter.bsv` | `send_request(port_id, addr, is_write)` / `get_response(port_id)` — port-indexed multi-tenant DRAM access. |
| `OffChipCreditHubIfc` | `OffChipCredit.bsv` | `read_granted(client_id)` / `write_granted(client_id)` — combinational per-client grant signals, driven each cycle by the centralized arbiter. |
| `OffChipCreditTryIfc` | `OffChipCredit.bsv` | `try_consume_read(client_id)` / `try_consume_write(client_id)` — legacy ActionValue interface where callers race for a single grant per pool per cycle. |
| `FileReader_IFC#(t)` | `FileReader.bsv` | `readNext()` / `isDone()` — streaming typed entries from a simulation hex file via DRAM-timed reads. |

## Dependencies

| Directory | Usage |
|-----------|-------|
| `src/Parameters.bsv` | `OFFCHIP_CREDIT_CLIENTS`, `OFFCHIP_READ_REFILL_PER_CYCLE`, `OFFCHIP_WRITE_REFILL_PER_CYCLE`, `OFFCHIP_READ_BUCKET_MAX`, `OFFCHIP_WRITE_BUCKET_MAX`, and other compile-time constants. (Ramulator-specific params like `USE_RAMULATOR`, `RAMULATOR_BITS_PER_REQUEST` exist but are not exercised.) |
| `src/Types.bsv` | Base type definitions. |
| `src/DebugFlags.bsv` | Conditional debug-display macros. |

## Design Decisions

- **CReg-based token buckets**: `OffChipCredit` uses `mkCReg(2, ...)` so that refill (port 0) and debit (port 1) can occur in the same cycle without conflict, with refill taking lower priority.
- **Hub vs. Try arbitration**: The Hub interface (`mkOffChipCreditMultiArbiter`) can grant multiple clients per cycle by scanning all of them in a single rule, making it bandwidth-efficient for large client counts. The Try interface (`mkOffChipCreditArbiter`) grants at most one client per pool per cycle. Hub is the active one in `ModernHeteroSystem`; Try is kept for backward compatibility.
- **Bypass modules**: Credit interfaces have bypass/passthrough variants (`mkOffChipCreditClientBypass`, `mkOffChipCreditMultiBypass`, `mkOffChipCreditTryBypass`) for unconstrained testing.
- *(Ramulator legacy)* **Upper-address port encoding**: The arbiter packs the 8-bit port ID into bits `[63:56]` of the 64-bit address sent to Ramulator, then strips it on the way back.
- *(Ramulator legacy)* **Two-stage response buffering in the arbiter**: Each port has a `responses_buffer` FIFO feeding a `responses_to_world` FIFO, decoupling drain rate from downstream consumption.
