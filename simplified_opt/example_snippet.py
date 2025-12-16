    partition = FlatPartition(
        step_graph,
        load_input,
        load_control,
        partition_rank=1,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=False,
        num_consumers=n_routed_experts,
    )

    output_streams = []
    for i in range(n_routed_experts):
        # ---------- flatten ----------
        # input:  [Dyn,1] (tile: [1,HID])
        # output: [Dyn]   (tile: [1,HID])
        flatten_input = Flatten(
            graph=step_graph,
            input=(partition, i),
            min_rank=0,
            max_rank=1,
        )

        # ---------- reshape----------
        # input:  [Dyn]                                    (tile: [1,HID])
        # output: [Dyn // tile_b, tile_b]   (tile: [1,HID])
        # Note) For simplicity, we express ((Dyn + tile_b - 1) // tile_b) as (Dyn // tile_b)
        reshape_to_tile = ReshapePadStream(
            graph=step_graph,
            input=flatten_input,
            chunk_size=tile_b,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=init_fn.Zero(shape=(1, HID), dtype=Float32()),
            have_pad_stream=True,
        )

        # ---------- Accum (1d, retile_row) ----------
        # input:  [Dyn // tile_b, tile_b]    (tile: [1,HID])
        # output: [Dyn // tile_b]            (tile: [tile_b,HID])
        retile_row_accum = Accum(
            graph=step_graph,
            input=reshape_to_tile.data_tuple(),
            output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_b, HID)),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, HID), dtype=Float32()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        retile_row_accum_pad = Accum(
            graph=step_graph,
            input=reshape_to_tile.pad_tuple(),
            output_stream_dtype=Tile(tile_dtype=Bool(), shape=(tile_b, 1)),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, 1), dtype=Bool()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # ********** LinearOffChipLoadRef **********
        # input (ref):  [Dyn // tile_b]
        # output:       [Dyn // tile_b, 1, n_tile_inter] (tile: [HID, tile_inter])
        #        (underlying weight: [HID, INTER])
        weight_load = LinearOffChipLoadRef(
            graph=step_graph,
            ref=retile_row_accum,
            underlying=torch.randn(HID, INTER),
            stride=(INTER // tile_inter, 1),
            out_shape_tiled=(HID // HID, INTER // tile_inter),
            tile_row=HID,
            tile_col=tile_inter,
            par_dispatch=4,
        )

        # ********** Flatten  **********
        # input:  [Dyn // tile_b, 1, n_tile_inter] (tile: [HID, tile_inter])
        # output: [Dyn // tile_b, n_tile_inter]       (tile: [HID, tile_inter])
        flatten_weight = Flatten(
            graph=step_graph,
            input=weight_load,
            min_rank=0,
            max_rank=1,
        )

        # ---------- Reshape, Expand ----------
        # input:  [Dyn // tile_b]               (tile: [tile_b,HID])
        # output: [Dyn // tile_b, n_tile_inter] (tile: [tile_b,HID])
        # Here, as an syntactic sugar, we use RepeatStatic which is equivalent to Reshape + ExpandStatic
        repeat_input = RepeatStatic(
            graph=step_graph, input=retile_row_accum, repeat_factor=n_tile_inter
        )

        # -*-*-*-*-* Map (matmul) -*-*-*-*-*
        # in1: [Dyn // tile_b, n_tile_inter] (tile: [tile_b,HID])
        # in2: [Dyn // tile_b, n_tile_inter] (tile: [HID, tile_inter])
        # out: [Dyn // tile_b, n_tile_inter] (tile: [tile_b, tile_inter])
        matmul_map = BinaryMap(
            graph=step_graph,
            in1=repeat_input,
            in2=flatten_weight,
            fn=map_fn.Matmul(),
            write_back_mu=False,
            compute_bw=1024,
        )

        # ---------- accum (retilecol) ----------
        # input:  [Dyn // tile_b, n_tile_inter] (tile: [tile_b, tile_inter])
        # output: [Dyn // tile_b]               (tile: [tile_b, INTER])
        retile_col_accum = Accum(
            graph=step_graph,
            input=matmul_map,
            output_stream_dtype=Tile(tile_dtype=Float32(), shape=(tile_b, INTER)),
            fn=accum_fn.RetileCol(),
            init_fn=init_fn.Empty(shape=(tile_b, 0), dtype=Float32()),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=1024,
        )

        # ---------- Flatmap (fn = retilestreamify) ----------
        # input:  [Dyn // tile_b]   (tile: [tile_b, INTER])
        # output: [Dyn]             (tile: [1, INTER])
        retile_streamify = FlatmapFilterRowStreamify(
            graph=step_graph,
            input=retile_col_accum,
            mask=retile_row_accum_pad,
        )

        # Replace the Dyndim using the information we already know for more accurate
        # off-chip traffic and on-chip memory usage.
        # In our case, we can use the Dyndim in the output of the partition stream
        retile_streamify.stream.shape = (partition.stream_list[i].shape[0],)

        # # Before retile_streamify shape: (FlatmapFilterRowStreamify_11_dyn,)
        # # After retile_streamify shape: (SelectGen_0_000,)

        output_streams.append(retile_streamify)

    # ---------- Reassemble ----------
    # input:  [Dyn]             (tile: [1, INTER])
    # select: [1, B] (tile: multihot)
    # output: [1, B, 1] (tile: [1, INTER])
    reassemble = FlatReassemble(
        graph=step_graph,
        inputs=output_streams,
        control=load_control,
        reassemble_rank=0,
        switch_cycles=[1] * n_routed_experts,
        write_back_mu=True,
    )
    reassemble.stream.shape = reassemble.stream.shape[:-1] + (1,)