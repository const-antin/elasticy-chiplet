"""Fixed-shape global-ID read with owner predicate and zero invalid traffic.
Optional IR fields are implemented in the numerical backend. Hardware lowering
must explicitly implement this predicate before accepting this operator.
"""
import torch
from step_py.ops import RandomOffChipLoad

class OwnerRandomOffChipLoad(RandomOffChipLoad):
    def __init__(self,graph,local_cache,global_ids,*,owner_rank,owner_shards,global_tiles,group_id=0):
        if not 0<=owner_rank<owner_shards or global_tiles<0:raise ValueError('invalid ownership domain')
        expected=len(range(owner_rank,global_tiles,owner_shards))
        if local_cache.ndim!=2 or len(local_cache)!=expected:raise ValueError('local cache must contain exactly the owned round-robin rows')
        storage=local_cache if expected else torch.zeros(1,local_cache.shape[1],dtype=local_cache.dtype,device=local_cache.device)
        super().__init__(graph,storage,global_ids,1,local_cache.shape[1],0,1,group_id=group_id)
        self.owner_rank=owner_rank;self.owner_shards=owner_shards;self.global_tiles=global_tiles
        self.track_traffic=True
