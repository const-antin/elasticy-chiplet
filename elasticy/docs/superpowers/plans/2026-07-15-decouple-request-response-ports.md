# Decouple request/response (and data) ports in the VC interconnect — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a producer's output port `i` feed *any* consumer input port `j` (independently), so one unit can drive e.g. `(s1,p0)` and `(s2,p0)` concurrently from two different output ports, each with its own flow control.

**Architecture:** Split the virtual channel's conflated role. The `vc` field stays the **source output port `i`** (owns the source-side credit counter + mesh buffer lane). A new `eject_port` field on every flit carries the **destination input port `j`** (= the target `GlobalPortID.pid`) and governs which ext-port a flit is ejected on at its destination node. Routers eject by `eject_port` instead of by `vc`. Credits return to port `i` by stamping the returning credit's `eject_port` with the incoming data flit's `vc`. The BSV control/data logic already keys on the target gpid, so the only code changes are in the interconnect and (to lift the compiler-side restriction) one validator function.

**Tech Stack:** Bluespec SystemVerilog (bsc), Bluesim; Python 3 (program validator); GNU Make build wrapper.

## Global Constraints

- **Behavior-preserving when `j == i`.** For every existing program `eject_port == vc == i`, so ejection must be bit-identical to today. All existing tests must pass unchanged. This is the primary safety property.
- **Work on branch `decouple-request-response-port`** (already created; based on the merge of `origin/multichip-example` @ `3e86c68` into `main`). Do not touch `main`.
- **`NUM_PORTS == 4`**, `VCID = Bit#(TLog#(NUM_PORTS))` (2 bits), `PortID = UInt#(TLog#(NUM_PORTS))` (2 bits). The mesh routers are `mkVCRouter4` (4 VCs). There are exactly 4 ext ports per router node.
- **Build/run a Bluesim test:** `make lightning TOPFILE=<path.bsv> TOPMODULE=<mkModule> b_all`. Re-run just the sim after a first build: `make b_sim TOPFILE=<path.bsv> TOPMODULE=<mkModule>`. A test passes by calling `test_success()` (BDPI) and fails via `test_failure()`; the `Test`/`Empty` module drives itself with `mkAutoFSM`.
- **Commit after each task** with a descriptive message ending in the `Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>` trailer.

---

## File map

- **Modify** `src/Interconnect/InterconnectTypes.bsv` — add `eject_port` to `VCFlit` (Task 1).
- **Modify** `src/Interconnect/VCInterconnect.bsv` — stamp `eject_port` at the two flit construction sites (Task 1); rewrite `mkVCRouter4` ext-ejection to select by `eject_port` (Task 2).
- **Create** `test/Interconnect/VCEjectPortTest.bsv` — focused decoupling + credit-return tests (Task 2).
- **Modify** `res/validate_program.py` — remove `check_ports` and its call (Task 3).
- **No changes** to handshakes, groups, scheduler, or `DataWithTarget` — they already key on the target gpid.

---

## Task 1: Add `eject_port` field to `VCFlit` and stamp it (behavior-preserving)

**Files:**
- Modify: `src/Interconnect/InterconnectTypes.bsv:30-37` (the `VCFlit` struct)
- Modify: `src/Interconnect/VCInterconnect.bsv:768-775` (`mkVCInputUnit.get_next`)
- Modify: `src/Interconnect/VCInterconnect.bsv:830-843` (`mkVCOutputUnit` credit emission in `do_ack`)

**Interfaces:**
- Produces: `VCFlit#(data_t)` gains a field `VCID eject_port;`. This propagates to `VCDataFlit`, `VCCreditFlit`, `WideVCFlit` (all typedefs over `VCFlit`). Task 2 consumes `flit.eject_port`.

This task adds the field and populates it correctly, but does **not** change ejection yet (routers still eject by `vc`). Because every existing program has `j == i`, the stamped `eject_port` equals the port a flit already ejects on, so behavior is unchanged. The gate is "existing interconnect tests still pass."

- [ ] **Step 1: Add the field to `VCFlit`**

In `src/Interconnect/InterconnectTypes.bsv`, change the `VCFlit` struct (currently):

```bsv
typedef struct {
    VCID vc;
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    data_t data;
} VCFlit#(type data_t) deriving (Bits, FShow);
```

to:

```bsv
typedef struct {
    VCID vc;         // source output port i: owns source-side credit counter + mesh buffer lane
    VCID eject_port; // destination input port j: which ext-port to eject on at the destination node
    XLoc src_x;
    YLoc src_y;
    XLoc x;
    YLoc y;
    data_t data;
} VCFlit#(type data_t) deriving (Bits, FShow);
```

- [ ] **Step 2: Stamp `eject_port` on data flits at injection**

In `src/Interconnect/VCInterconnect.bsv`, `mkVCInputUnit`'s `get_next` method (around line 768) currently returns:

```bsv
    method ActionValue#(VCDataFlit) get_next();
        data_in.deq;
        return VCDataFlit {
            vc: vc_id, data: data_in.first.data,
            src_x: xl, src_y: yl,
            x: data_in.first.x, y: data_in.first.y
        };
    endmethod
```

Change it to derive `eject_port` from the packed `ChannelMessage`'s target port (`id.pid`):

```bsv
    method ActionValue#(VCDataFlit) get_next();
        data_in.deq;
        ChannelMessage cm = unpack(data_in.first.data);
        return VCDataFlit {
            vc: vc_id,                        // source output port i (unchanged)
            eject_port: pack(cm.id.pid),      // destination input port j = target gpid.pid
            data: data_in.first.data,
            src_x: xl, src_y: yl,
            x: data_in.first.x, y: data_in.first.y
        };
    endmethod
```

(`cm.id.pid` is a `PortID` = `UInt#(TLog#(NUM_PORTS))`; `pack(...)` converts it to `VCID` = `Bit#(TLog#(NUM_PORTS))`, same width.)

- [ ] **Step 3: Stamp `eject_port` on returning credits**

In `src/Interconnect/VCInterconnect.bsv`, `mkVCOutputUnit`'s `do_ack` rule (around line 830) enqueues the credit:

```bsv
        data_out.deq;
        if (!vc_data_is_credit_free(data.data))
            credit_fifo.enq(VCCreditFlit {
                vc: vc_id, src_x: xl, src_y: yl,
                x: data.src_x, y: data.src_y, data: ?
            });
```

The credit must return to the source's port `i` (the owner of the counter), which is the incoming data flit's `vc`. Change to:

```bsv
        data_out.deq;
        if (!vc_data_is_credit_free(data.data))
            credit_fifo.enq(VCCreditFlit {
                vc: vc_id,
                eject_port: data.vc,   // return credit to the source's output port i (data flit's vc)
                src_x: xl, src_y: yl,
                x: data.src_x, y: data.src_y, data: ?
            });
```

- [ ] **Step 4: Build an existing interconnect test to confirm it compiles and still passes**

Run:

```bash
make lightning TOPFILE=test/Interconnect/VCInterconnectThroughputTest.bsv TOPMODULE=mkVCInterconnectThroughputTest b_all
```

Expected: builds cleanly and the sim ends with the test's normal PASS/completion output (no `bsc` type errors, no `test_failure`). Because `eject_port` is stamped but not yet consumed by ejection, behavior is identical to before.

- [ ] **Step 5: Build the routing/multi-VC test module to confirm no regression**

Run:

```bash
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv TOPMODULE=mkVCSimpleRoutingTest b_all
```

Expected: prints `VCSimpleRoutingTest PASSED` and calls `test_success()`.

- [ ] **Step 6: Commit**

```bash
git add src/Interconnect/InterconnectTypes.bsv src/Interconnect/VCInterconnect.bsv
git commit -m "Add eject_port field to VCFlit and stamp it (behavior-preserving)

VCFlit gains eject_port (destination input port j = target gpid.pid),
stamped from the ChannelMessage at data injection and from the data flit's
vc on returning credits. Ejection still keyed on vc, so behavior is
identical while j==i for all existing programs.

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Rewrite `mkVCRouter4` ext-ejection to select by `eject_port`

**Files:**
- Create: `test/Interconnect/VCEjectPortTest.bsv`
- Modify: `src/Interconnect/VCInterconnect.bsv:526-588` (the four `route_to_ext_0..3` rules in `mkVCRouter4`), and add one helper function near the existing `gE`/`ne` helpers (around line 238-246).

**Interfaces:**
- Consumes: `flit.eject_port` (Task 1).
- Produces: routers now eject a flit onto ext-port `k` iff the flit is at this node (`gE`) **and** `flit.eject_port == k`, scanning all VC buffers. Applies to both the data router and the credit router (both are `mkVCRouter4`).

The four `route_to_ext_j` rules currently look only at their own VC-`j` buffers (9 FIFOs) and eject VC-`j` onto ext-port `j`. After this change each `route_to_ext_j` considers **all** VC buffers (36 FIFOs) and ejects those whose `eject_port == j`. A FIFO head has exactly one `eject_port`, so the four ext rules never contend for the same FIFO head. Transit (directional) routing is unchanged — `eject_port` only matters once a flit has arrived (`gE`).

- [ ] **Step 1: Write the failing decoupling test**

Create `test/Interconnect/VCEjectPortTest.bsv` with a test that injects at source **port 1** a flit whose target `pid = 0`, and expects it ejected on the destination's **port 0** (not port 1). Source node `(1,1)` is non-corner; destination node `(1,0)` (`x=1,y=0`).

```bsv
import VCInterconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import CommitIfc::*;
import TestBase::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;
import Vector::*;

(* synthesize *)
module mkVCIC_EjectTest(VCInterconnectIfc#(2, 2, 4));
    let ic <- mkVCInterconnect(12, 0, 0);
    return ic;
endmodule

// A data ChannelMessage tagged with sid `s` and target input port `j` (id.pid = j).
function ChannelMessage make_msg(UInt#(16) s, PortID j);
    return ChannelMessage {
        id: GlobalPortID { sid: StreamID { id: s, compute_type: ComputeType_MU }, pid: j },
        body: tagged Tag_Data tuple4(tagged Tag_Scalar 0, 0, 0, 0)
    };
endfunction

function DataWithTarget make_data(XLoc tx, YLoc ty, UInt#(16) s, PortID j);
    return DataWithTarget { data: pack(make_msg(s, j)), x: tx, y: ty };
endfunction

// Inject at source port 1, target (x=1,y=0) with pid=0; expect ejection on dest port 0.
// IMPORTANT: the test must be BOUNDED (cycle budget) and NON-BLOCKING. The RED case
// (before the rewrite) ejects the flit on dest port 1, so dst_p0 never fills — a
// blocking `dst_p0.first` in the FSM would hang the sim forever (looks like a stall,
// not a clean failure). Drain both dest ports in free-running rules, latch what
// happened, and let a cycle-budgeted FSM decide pass/fail.
module mkVCEjectPortDecoupleTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_EjectTest;

    FIFOF#(DataWithTarget)     src_p1 <- mkFIFOF;     // source node (1,1), output port 1
    FIFOF#(ChannelMessageBits) dst_p0 <- mkFIFOF;     // dest node (1,0), input port 0
    FIFOF#(ChannelMessageBits) dst_p1 <- mkFIFOF;     // dest node (1,0), input port 1

    mkConnection(src_p1, ic.recv[1][1][1]);           // recv[y][x][port]
    mkConnection(ic.get[0][1][0], toPut(dst_p0));     // get[y][x][port]
    mkConnection(ic.get[0][1][1], toPut(dst_p1));

    Reg#(Bool)      sent        <- mkReg(False);
    Reg#(Bool)      got_p0      <- mkReg(False);
    Reg#(Bool)      got_p0_bad  <- mkReg(False);
    Reg#(Bool)      got_p1      <- mkReg(False);
    Reg#(UInt#(32)) cyc         <- mkReg(0);

    rule do_send if (!sent); src_p1.enq(make_data(1, 0, 77, 0)); sent <= True; endrule   // -> node (1,0), pid=0
    rule tick; cyc <= cyc + 1; endrule
    rule drain_p0 if (dst_p0.notEmpty);
        ChannelMessage x = unpack(dst_p0.first); dst_p0.deq;
        got_p0 <= True;
        if (x.id.sid.id != 77) got_p0_bad <= True;
    endrule
    rule drain_p1 if (dst_p1.notEmpty); dst_p1.deq; got_p1 <= True; endrule

    let fsm <- mkAutoFSM(seq
        await(got_p0 || got_p1 || cyc > 2000);
        action
            if (got_p1) begin
                $display("ERROR: flit ejected on dest port 1, not port 0");
                test_failure();
            end else if (!got_p0) begin
                $display("ERROR: flit never arrived on dest port 0 within budget (wrong-port ejection?)");
                test_failure();
            end else if (got_p0_bad) begin
                $display("ERROR: wrong sid on dest port 0");
                test_failure();
            end else begin
                $display("VCEjectPortDecoupleTest PASSED");
                test_success();
            end
        endaction
    endseq);
endmodule
```

- [ ] **Step 2: Run the test to verify it fails**

Run:

```bash
make lightning TOPFILE=test/Interconnect/VCEjectPortTest.bsv TOPMODULE=mkVCEjectPortDecoupleTest b_all
```

Expected: FAIL **cleanly and quickly** — the flit ejects on dest port 1 (VC-based ejection: source port 1 → dest port 1), so `drain_p1` latches `got_p1`, the FSM's `await` completes, and it prints `ERROR: flit ejected on dest port 1, not port 0` then `test_failure()`. This confirms the same-port restriction is still active. (The test is cycle-budgeted, so it never hangs — a hang would indicate a build/env problem, not RED.)

Run the sim under a shell `timeout` so any unexpected hang returns control promptly instead of tripping a stall watchdog, e.g. prefix the run or use `make b_sim` after building. If a `make lightning ... b_all` runs silently for a long time, that is the first-time full interconnect compile (expected, ~1-3 min), not a hang.

- [ ] **Step 3: Add the `geEj` ejection predicate helper**

In `src/Interconnect/VCInterconnect.bsv`, near the existing `gE`/`ne` helpers (around line 238-246), add:

```bsv
    // Eject predicate: flit is at this node AND targets ext-port j.
    function Bool geEj(Integer j, VCFlit#(data_t) f) = gE(f) && (f.eject_port == fromInteger(j));
```

- [ ] **Step 4: Rewrite `route_to_ext_0` to select by `eject_port` across all VC buffers**

Replace the existing `route_to_ext_0` rule (lines 526-540) with the version below. It uses `ne(fifo, pred)` (the existing `notEmpty && pred(first)` helper) with the `geEj(0)` predicate, over **all 36** input FIFOs. The `s` sel codes are the fixed FIFO indices documented at lines 260-265.

```bsv
    (* fire_when_enabled *)
    rule route_to_ext_0 if (
        ne(t0a,geEj0)||ne(t0b,geEj0)||ne(t1a,geEj0)||ne(t1b,geEj0)||ne(t2a,geEj0)||ne(t2b,geEj0)||ne(t3a,geEj0)||ne(t3b,geEj0)||
        ne(b0a,geEj0)||ne(b0b,geEj0)||ne(b1a,geEj0)||ne(b1b,geEj0)||ne(b2a,geEj0)||ne(b2b,geEj0)||ne(b3a,geEj0)||ne(b3b,geEj0)||
        ne(l0a,geEj0)||ne(l0b,geEj0)||ne(l1a,geEj0)||ne(l1b,geEj0)||ne(l2a,geEj0)||ne(l2b,geEj0)||ne(l3a,geEj0)||ne(l3b,geEj0)||
        ne(r0a,geEj0)||ne(r0b,geEj0)||ne(r1a,geEj0)||ne(r1b,geEj0)||ne(r2a,geEj0)||ne(r2b,geEj0)||ne(r3a,geEj0)||ne(r3b,geEj0)||
        ne(e0,geEj0)||ne(e1,geEj0)||ne(e2,geEj0)||ne(e3,geEj0)
    );
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        if      (ne(t0a,geEj0)) begin d=t0a.first; s=0;  end
        else if (ne(t0b,geEj0)) begin d=t0b.first; s=1;  end
        else if (ne(t1a,geEj0)) begin d=t1a.first; s=2;  end
        else if (ne(t1b,geEj0)) begin d=t1b.first; s=3;  end
        else if (ne(t2a,geEj0)) begin d=t2a.first; s=4;  end
        else if (ne(t2b,geEj0)) begin d=t2b.first; s=5;  end
        else if (ne(t3a,geEj0)) begin d=t3a.first; s=6;  end
        else if (ne(t3b,geEj0)) begin d=t3b.first; s=7;  end
        else if (ne(b0a,geEj0)) begin d=b0a.first; s=8;  end
        else if (ne(b0b,geEj0)) begin d=b0b.first; s=9;  end
        else if (ne(b1a,geEj0)) begin d=b1a.first; s=10; end
        else if (ne(b1b,geEj0)) begin d=b1b.first; s=11; end
        else if (ne(b2a,geEj0)) begin d=b2a.first; s=12; end
        else if (ne(b2b,geEj0)) begin d=b2b.first; s=13; end
        else if (ne(b3a,geEj0)) begin d=b3a.first; s=14; end
        else if (ne(b3b,geEj0)) begin d=b3b.first; s=15; end
        else if (ne(l0a,geEj0)) begin d=l0a.first; s=16; end
        else if (ne(l0b,geEj0)) begin d=l0b.first; s=17; end
        else if (ne(l1a,geEj0)) begin d=l1a.first; s=18; end
        else if (ne(l1b,geEj0)) begin d=l1b.first; s=19; end
        else if (ne(l2a,geEj0)) begin d=l2a.first; s=20; end
        else if (ne(l2b,geEj0)) begin d=l2b.first; s=21; end
        else if (ne(l3a,geEj0)) begin d=l3a.first; s=22; end
        else if (ne(l3b,geEj0)) begin d=l3b.first; s=23; end
        else if (ne(r0a,geEj0)) begin d=r0a.first; s=24; end
        else if (ne(r0b,geEj0)) begin d=r0b.first; s=25; end
        else if (ne(r1a,geEj0)) begin d=r1a.first; s=26; end
        else if (ne(r1b,geEj0)) begin d=r1b.first; s=27; end
        else if (ne(r2a,geEj0)) begin d=r2a.first; s=28; end
        else if (ne(r2b,geEj0)) begin d=r2b.first; s=29; end
        else if (ne(r3a,geEj0)) begin d=r3a.first; s=30; end
        else if (ne(r3b,geEj0)) begin d=r3b.first; s=31; end
        else if (ne(e0,geEj0))  begin d=e0.first;  s=32; end
        else if (ne(e1,geEj0))  begin d=e1.first;  s=33; end
        else if (ne(e2,geEj0))  begin d=e2.first;  s=34; end
        else if (ne(e3,geEj0))  begin d=e3.first;  s=35; end
        out_ext0_rw.wset(d);
        out_ext0_sel.wset(s);
    endrule
```

Add, at the top of this rule's scope (just before the rule, inside the module), the partial-application binding so `geEj0` resolves:

```bsv
    function Bool geEj0(VCFlit#(data_t) f) = geEj(0, f);
```

- [ ] **Step 5: Rewrite `route_to_ext_1`, `route_to_ext_2`, `route_to_ext_3` identically**

Apply the exact same transformation to the other three ext rules (lines 542-588). They are line-for-line identical to `route_to_ext_0` except for two substitutions each:

- `route_to_ext_1`: replace every `geEj0` with `geEj1`, and both `out_ext0_rw`/`out_ext0_sel` with `out_ext1_rw`/`out_ext1_sel`.
- `route_to_ext_2`: replace `geEj0`→`geEj2`, `out_ext0_*`→`out_ext2_*`.
- `route_to_ext_3`: replace `geEj0`→`geEj3`, `out_ext0_*`→`out_ext3_*`.

Add the matching partial-application bindings alongside `geEj0`:

```bsv
    function Bool geEj1(VCFlit#(data_t) f) = geEj(1, f);
    function Bool geEj2(VCFlit#(data_t) f) = geEj(2, f);
    function Bool geEj3(VCFlit#(data_t) f) = geEj(3, f);
```

The guard OR-list and the 36-way if/else body are otherwise **exactly** the block shown in Step 4 (all 36 FIFOs, same `s` codes) — only the predicate name and the output RWire names change.

- [ ] **Step 6: Run the decoupling test to verify it passes**

Run:

```bash
make lightning TOPFILE=test/Interconnect/VCEjectPortTest.bsv TOPMODULE=mkVCEjectPortDecoupleTest b_all
```

Expected: prints `VCEjectPortDecoupleTest PASSED` and calls `test_success()`. The flit injected at source port 1 (pid=0) is now ejected on dest port 0.

- [ ] **Step 7: Add and run a credit-return test (decoupled connection, > initial credit)**

Append this module to `test/Interconnect/VCEjectPortTest.bsv`. It sends 16 flits (> the 12 initial credits) on a decoupled connection (source non-corner node `(1,1)` port 1 → dest `(1,0)` port 0). If the returning credit went to the wrong source port, source port 1's counter would starve after 12 flits and the run would never reach 16.

```bsv
module mkVCEjectPortCreditTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_EjectTest;

    FIFOF#(DataWithTarget)     src_p1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) dst_p0 <- mkFIFOF;
    mkConnection(src_p1, ic.recv[1][1][1]);
    mkConnection(ic.get[0][1][0], toPut(dst_p0));

    Reg#(UInt#(8)) sent  <- mkReg(0);
    Reg#(UInt#(8)) recvd <- mkReg(0);
    Reg#(UInt#(32)) budget <- mkReg(0);

    rule do_send if (sent < 16);
        src_p1.enq(make_data(1, 0, 100, 0));   // node (1,0), pid=0
        sent <= sent + 1;
    endrule

    rule do_recv if (dst_p0.notEmpty);
        dst_p0.deq;
        recvd <= recvd + 1;
    endrule

    rule tick; budget <= budget + 1; endrule

    let fsm <- mkAutoFSM(seq
        await(recvd == 16 || budget > 5000);
        if (recvd == 16) begin
            $display("VCEjectPortCreditTest PASSED (recvd=%d)", recvd);
            test_success();
        end else begin
            $display("ERROR: only %d/16 flits delivered before timeout (credit starvation?)", recvd);
            test_failure();
        end
    endseq);
endmodule
```

Run:

```bash
make lightning TOPFILE=test/Interconnect/VCEjectPortTest.bsv TOPMODULE=mkVCEjectPortCreditTest b_all
```

Expected: prints `VCEjectPortCreditTest PASSED (recvd=16)`.

- [ ] **Step 8: Confirm existing interconnect tests still pass (j==i unchanged)**

Run both:

```bash
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv TOPMODULE=mkVCSimpleRoutingTest b_all
make lightning TOPFILE=test/Interconnect/VCInterconnectThroughputTest.bsv TOPMODULE=mkVCInterconnectThroughputTest b_all
```

Expected: both pass (`VCSimpleRoutingTest PASSED`; throughput test completes normally). These use `j == i`, so `eject_port == vc` and ejection is unchanged.

- [ ] **Step 9: Commit**

```bash
git add src/Interconnect/VCInterconnect.bsv test/Interconnect/VCEjectPortTest.bsv
git commit -m "Eject flits by eject_port in mkVCRouter4 (decouple source/dest ports)

route_to_ext_j now selects flits with eject_port==j across all VC buffers
(was: VC-j only), for both data and credit routers. A producer output port i
can now feed any consumer input port j; credits still return to source port i.
Behavior-preserving when j==i.

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Relax the compiler validator (remove `check_ports`)

**Files:**
- Modify: `res/validate_program.py:355-370` (delete `check_ports`), `:722` (remove its call), `:8` (update the header comment).

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `res/validate_program.py` no longer rejects programs where `targets[i].pid != i`. The dataflow check (`check_unit_inputs`) already seeds a consumer's fed input port from the target's `pid` (line 626: `external_in[...].add(int(m.group(3)))`), so it correctly handles `j != i` and still flags genuinely unfed ports — no change needed there.

- [ ] **Step 1: Derive a `j != i` fixture from a known-good program**

Rather than hand-author a validator-parseable file, derive the fixture from `test/Programs/Overlap.bsv` (which validates cleanly today, `j == i`) by editing exactly one target's `pid`. `Overlap.bsv:56` has a config whose `targets[1]` points at the PMU with `pid: 1` (so `j == i == 1`). Change that one `pid: 1` to `pid: 2`, making `j=2 != i=1` — a program `check_ports` rejects today.

```bash
SCRATCH=/private/tmp/claude-501/-Users-konstantinhossfeld-git-kunle-elasticy/a80bf21c-9af4-4087-8d2b-f22e930e1289/scratchpad
mkdir -p "$SCRATCH"
cp test/Programs/Overlap.bsv "$SCRATCH/prog_j_ne_i.bsv"
```

Then, in `$SCRATCH/prog_j_ne_i.bsv`, in the config at what was `Overlap.bsv:56`, find the second target — `TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, ...}` — and change `pid: 1` to `pid: 2`. (Edit only that one occurrence; leave the `targets[0]` CU target and all other configs untouched.)

- [ ] **Step 2: Run the validator on the fixture to verify it currently FAILS**

```bash
python3 res/validate_program.py "$SCRATCH/prog_j_ne_i.bsv"
```

Expected (before the change): a `check_ports` error `ERROR [port] ... with pid=2, but must be pid=1 (output port index must match input port)`, exit code 1.

- [ ] **Step 3: Remove `check_ports` and its call**

In `res/validate_program.py`:

1. Delete the entire `check_ports` function (lines 355-370):

```python
def check_ports(configs):
    errors = []
    for cfg in configs:
        self_sid = (cfg["stream_id"], cfg["compute_type"])
        for t in cfg["targets"]:
            target_sid = (t["target_sid"], t["target_type"])
            if target_sid == self_sid:
                continue
            if t["pid"] != t["port_idx"]:
                errors.append(
                    f"ERROR [port] line {cfg['line']}: {cfg['name']} "
                    f"targets[{t['port_idx']}] -> {t['target_type']}:{t['target_sid']} "
                    f"with pid={t['pid']}, but must be pid={t['port_idx']} "
                    f"(output port index must match input port)"
                )
    return errors
```

2. In `main()` (line 720-725), remove the `+ check_ports(configs)` term:

```python
    errors = (
        check_placements(configs, GRID_N)
        + check_parallel_configs(configs)
        + check_unit_inputs(configs, text)
    )
```

3. Update the module docstring (line 8): delete the `2) Port matching: ...` line, and renumber the remaining checks if desired (cosmetic).

- [ ] **Step 4: Run the validator on Fixture A to verify it now PASSES**

```bash
python3 res/validate_program.py "$SCRATCH/prog_j_ne_i.bsv"
```

Expected: `=== Program validation PASSED ...`, exit code 0.

- [ ] **Step 5: Confirm the dataflow safety net is intact (didn't over-remove)**

Verify `check_unit_inputs` is still assembled into `errors` (guards against accidentally gutting dataflow validation), and that its port-seeding still reads the target `pid`:

```bash
grep -n "check_unit_inputs(configs, text)" res/validate_program.py
grep -n "external_in\[.*\].add(int(m.group(3)))" res/validate_program.py
```

Expected: both lines are present (the call in `main`'s `errors` tuple, and the seed-by-`pid` line). This confirms `j != i` programs still get their consumer input ports seeded and genuinely unfed ports are still flagged.

- [ ] **Step 6: Confirm an existing real program still validates**

```bash
python3 res/validate_program.py test/Programs/Overlap.bsv
```

Expected: `=== Program validation PASSED ...` (Overlap uses `j == i`, unaffected).

- [ ] **Step 7: Commit**

```bash
git add res/validate_program.py
git commit -m "Remove check_ports: allow target pid != source output-port index

The interconnect now delivers a flit to the target input port j = gpid.pid
independent of the source output port i, so the compiler no longer needs
targets[i].pid == i. The dataflow check (check_unit_inputs) already seeds a
consumer's fed port from the target pid, so unfed ports are still caught.

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Full regression — confirm `j == i` behavior preserved end-to-end

**Files:** none modified. This task runs existing tests as the integration gate.

**Interfaces:**
- Consumes: the changes from Tasks 1-3.
- Produces: confidence that no existing program regressed.

- [ ] **Step 1: Run the interconnect test suite**

```bash
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv       TOPMODULE=mkVCSimpleRoutingTest        b_all
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv       TOPMODULE=mkVCMultiVCTest              b_all
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv       TOPMODULE=mkVCMultiDirectionTest       b_all
make lightning TOPFILE=test/Interconnect/VCInterconnectTest.bsv       TOPMODULE=mkVCBackpressureTest         b_all
make lightning TOPFILE=test/Interconnect/VCInterconnectThroughputTest.bsv TOPMODULE=mkVCInterconnectThroughputTest b_all
make lightning TOPFILE=test/Interconnect/IOtoICThroughputTest.bsv     TOPMODULE=mkIOtoICThroughputTest       b_all
```

Expected: each prints its `PASSED` line / completes normally, none call `test_failure`.

- [ ] **Step 2: Run the single-chip full-program flow (Overlap)**

Generate the program, then build+run the system that consumes it:

```bash
make lightning TOPFILE=test/Programs/Overlap.bsv TOPMODULE=mkPackedConfigsSmoke b_all
make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest b_all
```

Expected: the generator writes `instructions.hex`; `mkModernHeteroSystemTest` loads it, all schedulers finish, and the run ends with success (no `test_failure`, no deadlock/timeout). This exercises the real handshake + data path over the modified interconnect with `j == i`.

- [ ] **Step 3: Run the multi-chip full-program flow**

```bash
make lightning TOPFILE=test/Programs/OverlapMultiChip.bsv TOPMODULE=mkOverlapMultiChipSmoke b_all
make lightning TOPFILE=src/System/MultiChipSystem.bsv TOPMODULE=mkMultiChipSystemTest b_all
```

Expected: both steps complete; the cross-chip example finishes (confirms the added `VCFlit` field serializes correctly across cross-chip FIFOs).

- [ ] **Step 4: Run a couple of PMU/GEMM program tests as broader regression**

```bash
make lightning TOPFILE=test/GemmPMUIsolationTest.bsv TOPMODULE=mkGemmPMUIsolationTest b_all
make lightning TOPFILE=test/PMUAccumTest.bsv TOPMODULE=mkPMUAccumTest b_all
```

Expected: both complete successfully.

- [ ] **Step 5: Final verification note + commit (docs only, if any)**

If any test fails, do not proceed — treat it as a regression and debug (the change is behavior-preserving for `j == i`, so any failure is a real defect in Task 1/2). In particular, if a full-program run (Step 2/3) **deadlocks or times out**, suspect the response-ejection path: a response flit ejects at the requester's port `j` (its `id.pid`) and reaches the waiting output handshake only via the bridge's `requester_port` redispatch. If that redispatch proves insufficient, apply the spec's fallback — thread an explicit `eject_port = requester_port` for `Tag_Response` flits (set it in `mkHandshakeFabricBridge` Leg C / at injection) instead of deriving `eject_port` from `id.pid` in `mkVCInputUnit.get_next`. See the spec's "Risks to resolve during implementation" section.

If all pass, the decoupling is complete and safe. No code commit needed here unless you updated docs; if so:

```bash
git add -A
git commit -m "Regression pass: existing single-/multi-chip programs unaffected by port decoupling

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Notes / deferred work

- **End-to-end `j != i` full-program test.** The spec's item 7 asks for a full-program test of the `(s1,p0)+(s2,p0)`-from-two-output-ports scenario. This plan proves the mechanism deterministically at the interconnect level (Task 2, decoupling + credit tests) and lifts the compiler restriction (Task 3), but does **not** author a new full ModernHeteroSystem program with `j != i`, because writing correct configs/placements/hex blind is error-prone. Once the mechanism is landed, a follow-up can add such a program by adapting `test/Programs/Overlap.bsv` (route a producer's two output ports to two consumers' port 0), validated with the now-relaxed `res/validate_program.py`. Flag this to the user at handoff.
- **Head-of-line trade-off (accepted, from the spec):** two different sources both using output-port index `i` toward the same region share VC-`i` router buffers near that node — a throughput effect, never a shared credit counter. Out of scope.
