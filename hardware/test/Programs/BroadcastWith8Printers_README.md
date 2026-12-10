# Broadcast Tree with 8 Outputs - Test Program (All IO Units)

## Overview
This test program demonstrates a hierarchical broadcast tree that distributes data from a single counter to 8 printer outputs. **All components are contained within IO units** (`ReconfigurableIO_3META_Config`).

## Architecture

```
Counter (id=0, IO Unit)
    │
    ├─► Broadcast Level 1 (id=1, IO Unit)
          ├─► Broadcast Level 2-1 (id=2, IO Unit)
          │     ├─► Printer 1 (id=6, IO Unit)
          │     └─► Printer 2 (id=7, IO Unit)
          │
          ├─► Broadcast Level 2-2 (id=3, IO Unit)
          │     ├─► Printer 3 (id=8, IO Unit)
          │     └─► Printer 4 (id=9, IO Unit)
          │
          ├─► Broadcast Level 2-3 (id=4, IO Unit)
          │     ├─► Printer 5 (id=10, IO Unit)
          │     └─► Printer 6 (id=11, IO Unit)
          │
          └─► Broadcast Level 2-4 (id=5, IO Unit)
                ├─► Printer 7 (id=12, IO Unit)
                └─► Printer 8 (id=13, IO Unit)
```

## Components

All components use `ReconfigurableIO_3META_Config` with `ComputeType_IO`:

### Counter (Stream ID 0)
- **Type**: ReconfigurableIO_3META (Counter in mu1 slot)
- **Compute Type**: ComputeType_IO
- **Configuration**: Generates numbers 0-31
- **Output**: Port 0 → Broadcast Level 1 (IO Unit id=1, pid=0)

### Broadcast Level 1 (Stream ID 1)
- **Type**: ReconfigurableIO_3META (Broadcast in mu1 slot)
- **Compute Type**: ComputeType_IO
- **Input**: Port 0 (from Counter)
- **Outputs**: Ports 0-3 → Four Level 2 Broadcasts (IO Units ids=2-5, pids=0-3)
- **Function**: Distributes counter data to 4 second-level broadcasts

### Broadcast Level 2 (Stream IDs 2-5)
Four broadcast units, each configured as:
- **Type**: ReconfigurableIO_3META (Broadcast in mu1 slot)
- **Compute Type**: ComputeType_IO
- **Input**: One of ports 0-3 (from Level 1 Broadcast)
- **Outputs**: Ports 0-1 → Two Printers each (IO Units, different pids)
- **Function**: Further distributes data to 2 printers each

### Printers (Stream IDs 6-13)
Eight printer units that display the received data:
- **Type**: ReconfigurableIO_3META (Printer in mu1 slot)
- **Compute Type**: ComputeType_IO
- **Input**: Port 0 or 1 (from Level 2 Broadcasts)
- **Function**: Prints received values to console

## Why All IO Units?

All 14 components (1 counter + 5 broadcasts + 8 printers) are wrapped in **IO unit configurations** (`ReconfigurableIO_3META_Config`) with `ComputeType_IO`. This means:

1. **Unified Interface**: All components communicate through the IO unit infrastructure
2. **Consistent Addressing**: All use IO stream IDs (ComputeType_IO) 
3. **Meta Units as Submodules**: Counter, Broadcast, and Printer operations are placed in the `mu1` slot of IO units
4. **Routing Through IO Fabric**: All data flows through the IO interconnect fabric

This architecture keeps everything within the IO domain, which can be useful for:
- Consistent configuration and management
- Simplified routing and addressing
- Isolation from the META compute fabric

## Why Hierarchical?

Due to hardware constraints, each broadcast module can only output to 4 destinations (BROADCAST_NUM_OUTPUTS = 4). To achieve 8 final outputs, a 2-level hierarchical tree structure is used:
- Level 1: 1 broadcast → 4 outputs
- Level 2: 4 broadcasts × 2 outputs each = 8 total outputs

## Building and Running

### Build
```bash
make TOPFILE=test/BroadcastWith8Printers.bsv TOPMODULE=mkBroadcastWith8Printers b_all
```

### Run
```bash
build/bin/mkBroadcastWith8Printers_b_sim
```

## Expected Output
All 8 printers should display the same sequence of numbers from 0 to 31, demonstrating that the broadcast tree successfully distributes the counter's output to all 8 endpoints.

## Files
- **Source**: `test/BroadcastWith8Printers.bsv`
- **Executable**: `build/bin/mkBroadcastWith8Printers_b_sim`
- **Build Directory**: `build/bluesim/BroadcastWith8Printers_mkBroadcastWith8Printers/`

## Configuration Details

Each module is configured using the FSM (Finite State Machine) in sequence:
1. Counter configuration (max=32)
2. Broadcast Level 1 configuration
3. Four Broadcast Level 2 configurations
4. Eight Printer configurations
5. Close instruction stream
6. Run for 500 cycles
7. Display results and finish

The configuration uses the InstructionEncoder to serialize and send configurations to all modules through the reconfigurable architecture.

