# Actual native log excerpts

## pending-red.log

```text
OFFCHIP_TRANSACTIONS stores=0 reads=1 eviction_writes=16
FAIL unresolved offchip successor emitted payload before close cycle=2617 reads=2 next_valid=0
```

## pending-green.log

```text
OFFCHIP_TRANSACTIONS stores=0 reads=73 eviction_writes=16
PASS offchip pending neighbor local=9 remote=1 read_grants=148 write_grants=34 cycles=3193
OFFCHIP_TRANSACTIONS stores=0 reads=74 eviction_writes=16
```

## migration-red.log

```text
MIG_APPLY_LINK time=23920 branch=T prev_vp=0 idx=0 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23940 branch=F prev_vp=0 idx=1 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23960 branch=F prev_vp=0 idx=2 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23980 branch=F prev_vp=0 idx=3 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24000 branch=F prev_vp=0 idx=4 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24020 branch=F prev_vp=0 idx=5 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24040 branch=F prev_vp=0 idx=6 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_PHYSICAL_NK_COMMIT time=25900 request_time=25900 vp=0 dst_set=1 idx=7 requested_NK=0 observed_NK=0
MIG_APPLY_LINK time=25910 branch=F prev_vp=0 idx=7 NK=3 next_ref=2 mapping=2048 tier=2 evicting=1 evict_vp=0 evict_phase=8
MIG_MAP_FLIP_REQUEST time=25910 vp=0 src_set=0 dst_set=1
FAIL migration lost successor or tail payload
```

## migration-green.log

```text
MIG_APPLY_LINK time=23920 branch=T prev_vp=0 idx=0 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23940 branch=F prev_vp=0 idx=1 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23960 branch=F prev_vp=0 idx=2 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23980 branch=F prev_vp=0 idx=3 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24000 branch=F prev_vp=0 idx=4 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24020 branch=F prev_vp=0 idx=5 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24040 branch=F prev_vp=0 idx=6 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_PENDING_PATCH time=25900 mapping=2048 valid=1 kind=0 evicting=1 evict_vp=0 phase=8
MIG_PHYSICAL_NK_COMMIT time=25900 request_time=25900 vp=0 dst_set=1 idx=7 requested_NK=0 observed_NK=0
MIG_MAP_FLIP_REQUEST time=25910 vp=0 src_set=0 dst_set=1
MIG_PENDING_PATCH time=25910 mapping=2048 valid=1 kind=0 evicting=0 evict_vp=0 phase=8
MIG_APPLY_LINK time=25920 branch=F prev_vp=0 idx=7 NK=3 next_ref=2 mapping=3073 tier=3 evicting=0 evict_vp=0 evict_phase=8
OFFCHIP_TRANSACTIONS stores=0 reads=1 eviction_writes=16
PASS migration successor local=9 remote=2 reads=2 writes=34 cycles=2689
```

## migration-late-control.log

```text
MIG_APPLY_LINK time=23920 branch=T prev_vp=0 idx=0 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23940 branch=F prev_vp=0 idx=1 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23960 branch=F prev_vp=0 idx=2 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=23980 branch=F prev_vp=0 idx=3 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24000 branch=F prev_vp=0 idx=4 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24020 branch=F prev_vp=0 idx=5 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_APPLY_LINK time=24040 branch=F prev_vp=0 idx=6 NK=2 next_ref=0 mapping=2048 tier=2 evicting=0 evict_vp=0 evict_phase=0
MIG_PHYSICAL_NK_COMMIT time=25900 request_time=25900 vp=0 dst_set=1 idx=7 requested_NK=0 observed_NK=0
MIG_MAP_FLIP_REQUEST time=25910 vp=0 src_set=0 dst_set=1
MIG_APPLY_LINK time=26030 branch=F prev_vp=0 idx=7 NK=3 next_ref=2 mapping=3073 tier=3 evicting=0 evict_vp=0 evict_phase=8
OFFCHIP_TRANSACTIONS stores=0 reads=1 eviction_writes=16
PASS migration successor local=9 remote=2 reads=2 writes=34 cycles=2689
```
