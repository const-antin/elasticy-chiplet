# Source injection: no additional one-lane-per-group bound

Checked against the cached hardware's source snapshot `fc2d79c6` and the
current compiler. A group's total outgoing tile count must **not** be treated
as a one-tile-per-cycle injection floor merely because its operators share
a physical coordinate.

* `HybridVCRouter.bsv` creates four independent local injection FIFOs.
* `HybridVCTransportNode.bsv:60` instantiates one `inject_payload` rule for
  each of the four source ports, connecting source `p` to injection FIFO `p`.
* `ModernHeteroSystem.bsv:469` wires each PMU group's `sends[p]` through its
  own handshake bridge to source endpoint `p`. IO, CU and MMU groups use the
  same per-port construction.
* `packed_codegen.rs`, when assigning `targets_slots[k]`, rejects two mesh
  channels sharing an output port in one configuration. Thus the emitted
  mapping's per-source-port tile-service floor is already covered by its
  largest individual mesh channel. The channel map currently omits the
  source-port number; its correlation key is a logical operator/output ID,
  not a physical source-port ID.

This does not prove four simultaneous commits or rule out internal unit
scheduling limits. Outputs taking the same first XY hop still contend for
one physical directional link; the existing directed-link audit includes
their summed traffic. Different source ports or private VCs do not add
lanes to that link. Dynamic arbitration, control and producer readiness
remain outside these whole-phase service bounds.

Consequently this check adds no stronger numerical floor to the existing
Mamba or DFlash reports. It specifically rejects an unsupported aggregate
source-group floor; it does not claim the network has no bottlenecks.
