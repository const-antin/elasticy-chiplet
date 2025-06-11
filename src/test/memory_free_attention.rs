#[cfg(test)]
mod test {
    use core::f32;

    use dam::channel::ChannelID;

    use crate::test::testbench_utils::utils::TestbenchConstructor;

    pub fn memory_free_attention_bounded(
        in_q: ChannelID,
        in_k: ChannelID,
        in_v: ChannelID,
        short_depth: usize,
    ) -> ChannelID  {
        let mut builder = TestbenchConstructor::new();

        
    let broadcast = builder.broadcast(in_q, 2);
    let (broadcast1_rcv, broadcast2_rcv) = (broadcast.remove(0), broadcast.remove(0));
    let bufferize1_rcv = builder.bufferize(in_k, 1);
    let repeat1_rcv = builder.repeat_ref(bufferize1_rcv, broadcast1_rcv, 1);
    let flatmap1_rcv = builder.streamify(repeat1_rcv);    
    let broadcast2 = builder.broadcast(flatmap1_rcv, 2);
    let (broadcast3_rcv, broadcast4_rcv) = (broadcast.remove(0), broadcast.remove(0));
    let repeat2_rcv = builder.repeat_ref(broadcast2_rcv, broadcast3_rcv, 1);
    let map1_rcv: ChannelID = builder.mul(repeat2_rcv, broadcast4_rcv);
    let scan1_rcv = builder.exclusive_scan_max(map1_rcv, crate::hwsim::scalar::Scalar::FP32(f32::NEG_INFINITY), 1);
    // let scan1_rcv: ChannelID = builder.scan(
    //     map1_rcv,
    //     |x, ((_old_acc, new_acc), _elem)| {
    //         let old_acc = new_acc;
    //         let new_acc = x.max(new_acc);
    //         ((old_acc, new_acc), x)
    //     },
    //     || ((f64::NEG_INFINITY.into(), 0.0.into()), 0.0.into()),
    //     1,
    // );

    // TODO Map to get (e^(acc-max(acc, x)), e^(x-max(acc,x)))
    let map2_rcv_a = builder.map_exp(scan1_rcv);
    let map2_rcv_b = builder.map_exp(scan1_rcv);
    // let (map2_snd, map2_rcv) = ctx.bounded(short_depth);
    // ctx.add_child(map::Map::new(scan1_rcv, map2_snd, |x| {
    //     let ((old_acc, new_acc), elem) = x;
    //     let result = if old_acc == f64::NEG_INFINITY.into() {
    //         (0.0.into(), (elem - new_acc).exp())
    //     } else {
    //         ((old_acc - new_acc).exp(), (elem - new_acc).exp())
    //     };
    //     result
    // }));

    ctx.add_child(map::Map::new(scan1_rcv, map2_snd, |x| {
        let ((old_acc, new_acc), elem) = x;

        // Precompute differences
        let delta_elem = (elem - new_acc).exp();
        let delta_old = (old_acc - new_acc).exp();

        // Predicate: 1.0 if old_acc == -inf, else 0.0
        let is_neg_inf = (old_acc == f64::NEG_INFINITY.into()) as u8 as f64;
        let not_neg_inf = 1.0 - is_neg_inf;

        // First output: conditional between 0.0 and delta_old
        let first = is_neg_inf * 0.0 + not_neg_inf * delta_old;

        // Second output: always delta_elem
        let second = delta_elem;

        (first.into(), second.into())
    }));

    let ((old_acc, new_acc), elem) = builder.unzip(scan1_rcv);

    let delta_old_diff = builder.sub(old_acc, new_acc);
    let delta_old = builder.map_exp(delta_old_diff);
    let delta_elem_diff = builder.sub(elem, new_acc);
    let second = builder.map_exp(delta_elem_diff);
    let pred = builder.gt(old_acc, f64::NEG_INFINITY.into());
    let first = builder.mul(pred, delta_old);


    let broadcast3a = builder.broadcast(first, 2);
    let (broadcast5_rcv_a, broadcast6_rcv_a) = (broadcast3a.remove(0), broadcast3a.remove(0));
    let broadcast3b = builder.broadcast(second, 2);
    let (broadcast5_rcv_b, broadcast6_rcv_b) = (broadcast3b.remove(0), broadcast3b.remove(0));


    // Summing across the rows and updating to get denominator
    let accum1_rcv = builder.accum_scale_add(broadcast5_rcv_a, broadcast5_rcv_b); // |(x, y), acc| acc * x + y, || ValType::default(), 1,

    // Bufferizing the result
    let bufferize2_rcv = builder.bufferize(broadcast6_rcv, 1);

    // Broadcasting softmax(qk^T) to create reference stream for repeating
    let broadcast7 = builder.broadcast(bufferize2_rcv, 2);

    let (broadcast11_rcv, broadcast12_rcv) = (broadcast7.remove(0), broadcast7.remove(0));
    let bufferize3_rcv = builder.bufferize(in_v, 1);
    let repeat3_rcv = builder.repeat_ref(bufferize3_rcv, broadcast11_rcv, 1);
    let flatmap2_rcv = builder.streamify(repeat3_rcv);
    let flatmap3_rcv = builder.streamify(broadcast12_rcv);
    let accum2_rcv = builder.accum_scale_add(flatmap3_rcv, flatmap2_rcv); // |((x, y), z), acc| acc * x + z * y, rank=1, ValType::default()

    let out = builder.div(accum2_rcv, accum1_rcv);

    out
}
}