# Generated graph.pb version tracking

* `dynamic_par/hwsim/static_coarse/20251102`
    * Matrices transposed
        * Should not run PushTranspose pass. All the matmuls are set to be `weight_transposed = True`
        * The PushTranspose pass will fail in hwsim because it propagates transposes up the rhs for every matmul nodes. This is correct if all the matmuls are matrix multiplications with weight loaded from off-chip memory. However, the pass can fail if there are two views that require different transpose behaviors or if the matmul is between intermediate tensors.
    * Rolled back to use `MetadataGen`
        * Initially I replaced them to `LinearOffChipLoad` to eliminate introducing an additional node.
        * However, after discussing with Nathan, we decided to leave `SelectGen` and `MetadataGen` as a separate operators as these not only load different data types (scalar tile and multihot) that require padding, but also makes the file IO easier as we can identify at the operator level which has to load actual data. For now, only the `SelectGen` and `MetadataGen` operators require the hex file with data. We also generate metadata hex files, but they won't be used as we assume statically shaped tensors being loaded for these operators which is included in the `graph.pb`. However, we leave the logic to generate the metadata hex files as they will be necessary later when we try to load in tensors with runtime-determined shape from off-chip memory.
    * Functions decomposed
    * ✓ parse_to_nodes_graph
    

    * Todo
        * Need to finish adding decomposition support for the functions
        * Need to see whether it runs the passes
    