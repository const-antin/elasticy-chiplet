//! BSV-only IO lowering. The Rust simulator deliberately retains its IOCfg ABI.
use super::codegen_config::scalar_to_bf16_bits;
use crate::compiler::graph::{
    nodes::{self, Node},
    tile::SymTileDim,
};
use dam::channel::ChannelID;
use std::collections::HashMap;

#[derive(Clone, Debug)]
pub struct AddressStream {
    pub direction: String,
    pub start: String,
    pub shape: Vec<usize>,
    pub stride: Vec<String>,
    pub base: String,
    pub bits: String,
    pub transposed: bool,
    pub file: i32,
    pub tensor_reader: bool,
    /// Control sources preserve shape-derived stops but carry no tile boundary.
    pub scalar_metadata: bool,
    pub ragged: Vec<bool>,
    pub ragged_file: i32,
    pub ragged_extents: Option<Vec<u32>>,
    pub write_advance_rank: Option<usize>,
}

#[derive(Clone, Debug)]
pub enum BsvIo {
    Stream(AddressStream),
    Literal {
        output: i32,
        value: u16,
        count: usize,
    },
}

/// Mock only tensor payload reads. Routing/sequence metadata and writer IDs
/// retain their real bindings; address and shape behavior is unchanged.
pub fn mock_tensor_reader(io: &mut BsvIo) {
    if let BsvIo::Stream(c) = io {
        if c.tensor_reader { c.file = -1; }
    }
}

#[derive(Clone, Copy)]
enum IoNode<'a> {
    Linear(&'a nodes::AddressReader),
    Dynamic(&'a nodes::AddressReaderRef),
    Random(&'a nodes::RandomAddressReader),
    Write(&'a nodes::AddressWriter),
    RandomWrite(&'a nodes::RandomAddressWriter),
    Select(&'a nodes::SelectGen),
    KvRead(&'a nodes::KvCacheRead),
    KvWrite(&'a nodes::KvCacheWrite),
}

fn dims(ds: &[SymTileDim]) -> Vec<usize> {
    ds.iter()
        .map(|d| match d {
            SymTileDim::Static(v) => *v,
            // Match the established BSV specialization of a dynamic invocation
            // placeholder to one. Runtime KV lengths live in start.KV, and ragged
            // extents in the embedded table, not in this static shape vector.
            SymTileDim::Dynamic(_) => 1,
        })
        .collect()
}

fn dense(shape: &[usize], bytes: &str) -> Vec<String> {
    let mut step = 1usize;
    let mut strides = vec!["0".into(); shape.len()];
    for (d, &extent) in shape.iter().enumerate().rev() {
        if extent != 0 {
            strides[d] = format!("({step} * {bytes})");
            step = step
                .checked_mul(extent)
                .expect("AddressStream shape overflows");
        }
    }
    strides
}

/// Lower directly from graph nodes so byte bases, physical tile dimensions,
/// scalar metadata rank, transpose and parallel offsets are not lost in IOCfg.
pub fn collect(
    nodes: &Vec<Box<dyn Node>>,
    ids: &[usize],
    outputs: &HashMap<ChannelID, u32>,
    inputs: &HashMap<ChannelID, u32>,
    _destinations: &HashMap<ChannelID, (usize, u32)>,
    _sid: usize,
    hardware_tile: usize,
) -> HashMap<usize, BsvIo> {
    let mut result = HashMap::new();
    let out_port = |ch| *outputs.get(&ch).expect("AddressStream output lane missing");
    let in_port = |ch| *inputs.get(&ch).expect("AddressStream input lane missing");
    for &ix in ids {
        let n = &nodes[ix];
        if let Some(lit) = n.as_any().downcast_ref::<nodes::Literal>() {
            result.insert(
                n.get_id(),
                BsvIo::Literal {
                    output: out_port(lit.output).try_into().unwrap(),
                    value: scalar_to_bf16_bits(&lit.value.data[0][0]),
                    count: lit.count,
                },
            );
            continue;
        }
        let any = n.as_any();
        let kind = if let Some(n) = any.downcast_ref() {
            IoNode::Linear(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::Dynamic(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::Random(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::Write(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::RandomWrite(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::Select(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::KvRead(n)
        } else if let Some(n) = any.downcast_ref() {
            IoNode::KvWrite(n)
        } else {
            continue;
        };
        let tile = n
            .get_tile_size()
            .expect("AddressStream node needs physical tile_size");
        let tile = dims(&tile);
        let elements = tile[0].checked_mul(tile[1]).expect("tile size overflow");
        let bits = format!("fromInteger({elements} * valueOf(SizeOf#(Scalar)))");
        let bytes = format!("fromInteger(({elements} * valueOf(SizeOf#(Scalar)) + 7) / 8)");
        let mut c = AddressStream {
            direction: String::new(),
            start: "tagged Self".into(),
            shape: vec![],
            stride: vec![],
            base: "0".into(),
            bits,
            transposed: false,
            file: 0,
            tensor_reader: matches!(kind, IoNode::Linear(_) | IoNode::Dynamic(_) | IoNode::Random(_) | IoNode::KvRead(_)),
            scalar_metadata: matches!(kind, IoNode::Select(_)),
            ragged: vec![],
            ragged_file: -1,
            ragged_extents: None,
            write_advance_rank: None,
        };
        let read = |p| format!("tagged Read {{output_idx: {p}}}");
        let write = |p| format!("tagged Write {{input_idx: {p}}}");
        let scaled = |ds: &[SymTileDim]| {
            dims(ds)
                .iter()
                .map(|s| format!("({s} * {bytes})"))
                .collect()
        };
        match kind {
            IoNode::Linear(ar) => {
                let output_idx = out_port(ar.output);
                c.direction = read(output_idx);
                c.shape = dims(&ar.out_shape_tiled);
                c.stride = scaled(&ar.stride_tiled);
                c.base = parallel_base(
                    ar.par_offset,
                    &ar.stride_tiled,
                    ar.meta.parallel_factor,
                    &bytes,
                );
                c.transposed = ar.transposed_read;
                c.file = ar.file_path_id.try_into().unwrap();
                c.ragged = ar.ragged.clone();
                c.ragged_file = ar.ragged_file_path_id;
            }
            IoNode::Dynamic(ar) => {
                let (output_idx, pulse_in_idx, trigger_rank) =
                    (out_port(ar.output), in_port(ar.input), ar.trigger_rank);
                c.direction = read(output_idx);
                c.start = format!(
                    "tagged Pulse {{input_idx: {pulse_in_idx}, trigger_rank: {trigger_rank}}}"
                );
                c.shape = dims(&ar.out_shape_tiled);
                c.stride = scaled(&ar.stride_tiled);
                c.base = parallel_base(
                    ar.par_offset,
                    &ar.stride_tiled,
                    ar.meta.parallel_factor,
                    &bytes,
                );
                c.transposed = ar.transposed_read;
                c.file = ar.file_path_id.try_into().unwrap();
                if let Some(base) = ar.bsv_random_base_byte {
                    let beats = physical_beats(&dims(&ar.tensor_shape_tiled));
                    // Reference reads use the payload as an expert index and
                    // inherit the triggering stream's stop ranks. A plain
                    // Address start drops those boundaries during BSV lowering.
                    c.start = format!(
                        "tagged IndexedPulse {{input_idx: {pulse_in_idx}, scale: ({beats} * {bytes}), trigger_rank: {trigger_rank}}}"
                    );
                    c.base = format!("({base} + {})", c.base);
                }
            }
            IoNode::Random(ar) => {
                let (output_idx, addr_in_idx) = (out_port(ar.output), in_port(ar.input));
                c.direction = read(output_idx);
                c.shape = random_shape(ar.scale_row.unwrap(), ar.scale_col.unwrap());
                c.start = format!(
                    "tagged Address {{input_idx: {addr_in_idx}, scale: ({} * {bytes})}}",
                    c.shape.iter().product::<usize>()
                );
                c.stride = dense(&c.shape, &bytes);
                c.base = ar.base_addr_byte_offset.to_string();
                c.transposed = ar.transposed_read;
                // Scales describe the original storage tile, even after the
                // downtiler swaps tensor_shape_tiled. Walk its transpose and
                // transpose each physical payload independently in the core.
                if c.transposed {
                    c.shape.swap(0, 1);
                    c.stride.swap(0, 1);
                }
                c.file = ar.file_path_id.try_into().unwrap();
            }
            IoNode::Write(aw) => {
                let input_idx = in_port(aw.input);
                c.direction = write(input_idx);
                c.shape = dims(&aw.tensor_shape_tiled);
                c.stride = dense(&c.shape, &bytes);
                c.base = format!("({} * {bytes})", aw.par_offset);
                // visit_address_writer slices the final axis but does not
                // retain a stride vector. Restore its interleaved lane step.
                if aw.meta.parallel_factor > 1 {
                    let d = c
                        .stride
                        .len()
                        .checked_sub(1)
                        .expect("parallel writer needs an axis");
                    c.stride[d] = format!("({} * {bytes})", aw.meta.parallel_factor);
                    for s in &mut c.stride[..d] {
                        *s = format!("({} * {s})", aw.meta.parallel_factor);
                    }
                }
                c.file = aw.file_path_id.try_into().unwrap();
            }
            IoNode::RandomWrite(aw) => {
                let (input_data_idx, input_addr_idx) = (in_port(aw.input[0]), in_port(aw.input[1]));
                c.direction = write(input_data_idx);
                c.shape = random_shape(aw.scale_row.unwrap(), aw.scale_col.unwrap());
                c.start = format!(
                    "tagged Address {{input_idx: {input_addr_idx}, scale: ({} * {bytes})}}",
                    c.shape.iter().product::<usize>()
                );
                c.stride = dense(&c.shape, &bytes);
                c.base = aw.base_addr_byte.to_string();
                c.transposed = aw.transposed_write;
                // Input stays rows x cols; destination is cols x rows.
                // Advancing an input column advances one destination row.
                if c.transposed {
                    c.stride = vec![format!("(1 * {bytes})"), format!("({} * {bytes})", c.shape[0])];
                }
                c.file = aw.file_path_id.try_into().unwrap();
            }
            IoNode::Select(sg) => {
                let output_idx = out_port(sg.output);
                c.direction = read(output_idx);
                c.shape = dims(sg.tensor_shape_tiled.as_ref().unwrap());
                // Scalar metadata carries real graph rank. Tensor sources still
                // have logical tile_size here: SelectGen's downtiler preserves it.
                // hwsim_ser writes metadata_gen_hex_len=32/4 and
                // select_gen_hex_len=128/4 (not the tensor Scalar width).
                c.bits = if sg.is_meta { "32" } else { "128" }.into();
                c.stride = dense(&c.shape, if sg.is_meta { "4" } else { "16" });
                if tile != [1, 1] {
                    c.shape
                        .extend(tile.iter().map(|v| v.div_ceil(hardware_tile)));
                    // The file stores one selector per LOGICAL tile. Each
                    // physical subtile reuses that selector, not the next word.
                    c.stride.extend(["0".into(), "0".into()]);
                }
                c.file = sg.file_path_id.try_into().unwrap();
            }
            IoNode::KvRead(kr) => {
                let (output_idx, idx_in_idx, seq_len_in_idx, trigger_rank) = (
                    out_port(kr.output),
                    in_port(kr.idx),
                    in_port(kr.seq_len),
                    kr.trigger_rank,
                );
                c.direction = read(output_idx);
                c.shape = dims(&kr.out_shape_tiled);
                c.stride = scaled(&kr.stride_tiled);
                c.base = parallel_base(
                    kr.par_offset,
                    &kr.stride_tiled,
                    kr.meta.parallel_factor,
                    &bytes,
                );
                // CacheReadAddrGen emits logical tile indices. The downtiler
                // appends two physical subtile axes inside each logical tile.
                let physical_beats = physical_beats(&dims(&kr.tensor_shape_tiled));
                let logical_bytes = format!("({physical_beats} * {bytes})");
                c.start = format!("tagged KV {{idx_in_idx: {idx_in_idx}, seq_len_in_idx: {seq_len_in_idx}, row_stride: ({} * {logical_bytes}), position_stride: {logical_bytes}, last_only: False, trigger_rank: {trigger_rank}}}", kr.row_offset);
                c.base = format!("({} + {})", kr.bsv_base_byte, c.base);
                c.transposed = kr.transposed_read;
                c.file = kr.file_path_id.try_into().unwrap();
            }
            IoNode::KvWrite(kw) => {
                let (idx_in_idx, seq_len_in_idx, wdata_in_idx) =
                    (in_port(kw.idx), in_port(kw.seq_len), in_port(kw.wdata));
                c.direction = write(wdata_in_idx);
                assert!(kw.repeat_count > 0, "KVWrite repeat_count must be positive");
                c.shape = vec![kw.repeat_count];
                c.stride = vec![kw.per_head_stride_byte.to_string()];
                let physical = random_shape(kw.scale_row.unwrap(), kw.scale_col.unwrap());
                c.stride.extend(dense(&physical, &bytes));
                c.shape.extend(physical);
                c.base = kw.base_addr_byte.to_string();
                c.file = kw.file_path_id.try_into().unwrap();
                // CacheWriteAddrGen uses the SAME logical index expression
                // idx*row_offset + seq_len-1. Only the byte-named base/head
                // stride fields are already bytes.
                let physical_beats = physical_beats(&c.shape);
                let logical_bytes = format!("({physical_beats} * {bytes})");
                c.start = format!("tagged KV {{idx_in_idx: {idx_in_idx}, seq_len_in_idx: {seq_len_in_idx}, row_stride: ({} * {logical_bytes}), position_stride: {logical_bytes}, last_only: True, trigger_rank: 0}}", kw.row_offset);
            }
        }
        let reader_tensor = match kind {
            IoNode::Linear(r) => Some(&r.tensor_shape_tiled),
            IoNode::Dynamic(r) => Some(&r.tensor_shape_tiled),
            IoNode::KvRead(r) => Some(&r.tensor_shape_tiled),
            _ => None,
        };
        if let Some(tensor) = reader_tensor {
            align_reader_axes(&mut c, &dims(tensor));
        }
        if let IoNode::Linear(r) = kind {
            preserve_declared_linear_rank(&mut c, r.meta.out_shape.as_deref());
        }
        assert!(c.shape.len() <= 8, "AddressStream rank exceeds 8");
        assert_eq!(
            c.shape.len(),
            c.stride.len(),
            "AddressStream shape/stride rank mismatch"
        );
        assert!(
            c.shape.iter().all(|&d| u32::try_from(d).is_ok()),
            "AddressStream extent exceeds UInt32"
        );
        assert!(
            c.ragged.is_empty() || c.ragged.len() == c.shape.len(),
            "AddressStream ragged rank mismatch"
        );
        validate_transpose(c.transposed, &tile, hardware_tile);
        result.insert(n.get_id(), BsvIo::Stream(c));
    }
    result
}

fn random_shape(rows: usize, cols: usize) -> Vec<usize> {
    assert!(
        rows > 0 && cols > 0,
        "AddressStream random physical scales must be positive"
    );
    vec![rows, cols]
}

fn align_reader_axes(c: &mut AddressStream, tensor: &[usize]) {
    // Real protobufs may omit a singleton tensor-storage axis from out_shape
    // while retaining its stride (the Python Scan fixture stores [4,1], walks
    // [4]). The downtiler appends two physical axes to BOTH. Remove only those
    // redundant storage strides/flags; never invent an output token dimension
    // or shift the physical strides against the walk shape.
    if c.stride.len() <= c.shape.len() {
        return;
    }
    assert_eq!(
        tensor.len(),
        c.stride.len(),
        "reader storage/stride rank mismatch"
    );
    let excess = c.stride.len() - c.shape.len();
    let removable: Vec<_> = (0..tensor.len().saturating_sub(2))
        .rev()
        .filter(|&d| tensor[d] == 1)
        .take(excess)
        .collect();
    assert_eq!(
        removable.len(),
        excess,
        "reader has unmatched non-singleton storage axes"
    );
    for d in removable {
        if c.ragged.len() == c.stride.len() {
            c.ragged.remove(d);
        }
        c.stride.remove(d);
    }
}

/// LinearOffChipLoad declares an outer invocation axis in its Stream type,
/// separately from its address-walk shape. Preserve that declared boundary:
/// downstream operators already use it when lowering their stream ranks.
/// A singleton with zero stride changes only stop levels, never read addresses
/// or multiplicity. Do this AFTER redundant storage strides are removed.
fn preserve_declared_linear_rank(c: &mut AddressStream, declared: Option<&[SymTileDim]>) {
    let Some(declared) = declared else { return; };
    let mut declared = dims(declared);
    // Transposed linear readers swap the inner two physical subtile axes in
    // out_shape_tiled (c.shape) while meta.out_shape retains the pre-transpose order.
    if c.transposed && declared.len() >= 2 && c.shape.len() >= 2 && declared != c.shape {
        let dn = declared.len();
        let cn = c.shape.len();
        if declared[dn - 2] == c.shape[cn - 1] && declared[dn - 1] == c.shape[cn - 2] {
            declared.swap(dn - 2, dn - 1);
        }
    }
    if declared == c.shape { return; }
    let extra = declared.len().saturating_sub(c.shape.len());
    assert!(extra > 0 && declared[..extra].iter().all(|&d| d == 1)
            && declared[extra..] == c.shape,
        "linear reader declared stream shape {:?} disagrees with address walk {:?}",
        declared, c.shape);
    c.shape.splice(0..0, std::iter::repeat(1).take(extra));
    c.stride.splice(0..0, std::iter::repeat("0".to_string()).take(extra));
    if !c.ragged.is_empty() {
        c.ragged.splice(0..0, std::iter::repeat(false).take(extra));
    }
}

fn validate_transpose(transposed: bool, tile: &[usize], hardware_tile: usize) {
    assert!(!transposed || tile == [hardware_tile, hardware_tile],
        "AddressStream narrow transposed beat is unsupported: tile {tile:?}, hardware {hardware_tile}; full-tile transpose followed by a narrow mask loses data");
}

fn physical_beats(shape: &[usize]) -> usize {
    assert!(
        shape.len() >= 2,
        "KV stream needs its physical subtile axes"
    );
    shape[shape.len() - 2..]
        .iter()
        .filter(|&&d| d != 0)
        .try_fold(1usize, |n, &d| n.checked_mul(d))
        .expect("physical beat count overflow")
}

fn parallel_base(offset: usize, stride: &[SymTileDim], factor: u32, bytes: &str) -> String {
    if offset == 0 {
        return "0".into();
    }
    let last = *dims(stride)
        .last()
        .expect("parallel reader needs a stride axis");
    let factor = factor.max(1) as usize;
    assert_eq!(
        last % factor,
        0,
        "parallel stride must be divisible by lane count"
    );
    let offset = offset
        .checked_mul(last / factor)
        .expect("parallel byte offset overflow");
    format!("({offset} * {bytes})")
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::compiler::scalar::Scalar;
    fn sym(v: &[usize]) -> Vec<SymTileDim> {
        v.iter().copied().map(SymTileDim::Static).collect()
    }
    fn tile() -> [SymTileDim; 2] {
        [SymTileDim::Static(16), SymTileDim::Static(16)]
    }

    pub fn fixtures() -> Vec<BsvIo> {
        let edge = ChannelID::new;
        let mut ar = nodes::AddressReader::new(edge(), edge(), 10, Scalar::FP32(0.));
        ar.tile_size = Some(tile());
        ar.tensor_shape_tiled = sym(&[2, 1, 3]);
        ar.out_shape_tiled = sym(&[2, 1, 3]);
        ar.stride_tiled = sym(&[3, 3, 1]);
        ar.par_offset = 1;
        ar.transposed_read = true;
        let mut ragged = ar.clone();
        ragged.id = nodes::next_id();
        ragged.ragged = vec![true, false, false];
        ragged.ragged_file_path_id = 77;
        let mut dyn_ar = nodes::AddressReaderRef::new(edge(), edge(), 11, 2, Scalar::FP32(0.));
        dyn_ar.tile_size = Some(tile());
        dyn_ar.tensor_shape_tiled = sym(&[1, 2, 3]);
        dyn_ar.out_shape_tiled = sym(&[1, 2, 3]);
        dyn_ar.stride_tiled = sym(&[6, 3, 1]);
        dyn_ar.par_offset = 2;
        let mut random =
            nodes::RandomAddressReader::new(edge(), edge(), 12, 4096, Scalar::FP32(0.));
        random.tile_size = Some([SymTileDim::Static(32), SymTileDim::Static(48)]);
        random.transposed_read = true;
        // Exercise the real producer: scales retain the original 2x3 even
        // though tensor_shape_tiled is swapped for the reader's output.
        let random = super::super::downtiler::Downtiler::downtile_heterogeneous(
            vec![Box::new(random)], 16,
        ).remove(0);
        let mut aw = nodes::AddressWriter::new(edge(), 13, sym(&[2, 1, 3]), Scalar::FP32(0.));
        aw.tile_size = Some(tile());
        let mut rw = nodes::RandomAddressWriter::new(
            vec![edge(), edge()],
            edge(),
            14,
            sym(&[2, 3]),
            1usize << 40,
            Scalar::FP32(0.),
        );
        rw.tile_size = Some([SymTileDim::Static(32), SymTileDim::Static(48)]);
        rw.transposed_write = true;
        let rw = super::super::downtiler::Downtiler::downtile_heterogeneous(
            vec![Box::new(rw)], 16,
        ).remove(0);
        let sg = nodes::SelectGen::new_with_tile_size(
            edge(),
            15,
            [SymTileDim::Static(32), SymTileDim::Static(48)],
            sym(&[2, 1]),
            false,
        );
        let meta = nodes::SelectGen::new_with_tile_size(
            edge(),
            16,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            sym(&[1, 3]),
            true,
        );
        let scalar = nodes::SelectGen::new_with_tile_size(
            edge(),
            17,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![],
            true,
        );
        let kr = nodes::KvCacheRead::new(
            edge(),
            edge(),
            32,
            edge(),
            18,
            Some(tile()),
            false,
            sym(&[1, 2, 3]),
            sym(&[1, 2, 3]),
            sym(&[6, 3, 1]),
            Scalar::FP32(0.),
            2,
            0,
        );
        let kw = nodes::KvCacheWrite::new(
            edge(),
            edge(),
            65536,
            4,
            edge(),
            19,
            Some(tile()),
            sym(&[4, 2, 3]),
            16384,
            Scalar::FP32(0.),
            Some(2),
            Some(3),
            2048,
        );
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(ar),
            Box::new(ragged),
            Box::new(dyn_ar),
            random,
            Box::new(aw),
            rw,
            Box::new(sg),
            Box::new(meta),
            Box::new(scalar),
            Box::new(kr),
            Box::new(kw),
        ];
        let outputs = graph
            .iter()
            .flat_map(|n| n.get_outputs().into_iter().map(|ch| (ch, 3)))
            .collect();
        let inputs = graph
            .iter()
            .flat_map(|n| {
                n.get_inputs()
                    .into_iter()
                    .enumerate()
                    .map(|(i, ch)| (ch, i as u32))
            })
            .collect();
        let ids: Vec<_> = (0..graph.len()).collect();
        let mut lowered = collect(&graph, &ids, &outputs, &inputs, &HashMap::new(), 0, 16);
        embed_ragged_extents(
            &mut lowered,
            &HashMap::from([(
                77,
                std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/bsv/ragged.hex"),
            )]),
        );
        graph.iter().map(|n| lowered[&n.get_id()].clone()).collect()
    }

    #[test]
    fn unified_address_stream_mock_tensor_readers_preserve_controls_and_shapes() {
        let original = fixtures();
        let mut mocked = original.clone();
        for io in &mut mocked { mock_tensor_reader(io); }
        for (index, (before, after)) in original.iter().zip(&mocked).enumerate() {
            let mut expected = before.clone();
            if let BsvIo::Stream(c) = &mut expected {
                if [0, 1, 2, 3, 9].contains(&index) { c.file = -1; }
            }
            assert_eq!(format!("{after:?}"), format!("{expected:?}"), "fixture {index}");
        }
    }

    #[test]
    fn linear_declared_invocation_rank_preserves_addresses_and_boundaries() {
        let mut reader = nodes::AddressReader::new(ChannelID::new(), ChannelID::new(), 28, Scalar::FP32(0.));
        reader.tile_size = Some(tile());
        reader.out_shape_tiled = sym(&[1, 1, 128]);
        reader.tensor_shape_tiled = sym(&[1, 1, 1, 128]);
        reader.stride_tiled = sym(&[0, 128, 1]);
        reader.meta.out_shape = Some(sym(&[1, 1, 1, 128]));
        let output = reader.output;
        let id = reader.id;
        let graph: Vec<Box<dyn Node>> = vec![Box::new(reader)];
        let lowered = collect(&graph, &[0], &HashMap::from([(output, 3)]),
            &HashMap::new(), &HashMap::new(), 0, 16);
        let BsvIo::Stream(c) = &lowered[&id] else { panic!("expected stream") };
        assert_eq!(c.shape, [1, 1, 1, 128]);
        assert_eq!(c.shape.iter().product::<usize>(), 128);
        assert_eq!(c.stride[0], "0");
        assert_eq!(c.stride[3], "(1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))");
        assert_eq!(c.file, 28);
        assert_eq!(c.base, "0");
        // Independent mixed-radix walk: leading singleton adds one level only
        // at the whole-stream boundary, with exactly the same byte addresses.
        fn trace(shape: &[usize], stride: &[usize]) -> Vec<(usize, usize)> {
            (0..shape.iter().product()).map(|mut index| {
                let mut address = 0; let mut stop = 0; let mut closing = true;
                for (&extent, &step) in shape.iter().zip(stride).rev() {
                    let coordinate = index % extent; index /= extent;
                    address += coordinate * step;
                    if closing && coordinate + 1 == extent { stop += 1; }
                    else { closing = false; }
                }
                (address, stop)
            }).collect()
        }
        let old = trace(&[1, 1, 128], &[0, 128 * 512, 512]);
        let new = trace(&c.shape, &[0, 0, 128 * 512, 512]);
        assert_eq!(old.iter().map(|x|x.0).collect::<Vec<_>>(), new.iter().map(|x|x.0).collect::<Vec<_>>());
        assert_eq!(new[..127], old[..127]);
        assert_eq!(old[127].1, 3);
        assert_eq!(new[127].1, 4);
    }

    #[test]
    fn linear_declared_rank_shifts_ragged_flags_without_inventing_axes() {
        let BsvIo::Stream(mut c) = fixtures().remove(1) else { panic!() };
        let original = c.clone();
        preserve_declared_linear_rank(&mut c, None);
        assert_eq!(c.shape, original.shape);
        preserve_declared_linear_rank(&mut c, Some(&sym(&[2, 1, 3])));
        assert_eq!(c.shape, original.shape);
        preserve_declared_linear_rank(&mut c, Some(&sym(&[1, 2, 1, 3])));
        assert_eq!(c.ragged, [false, true, false, false]);
        assert_eq!(c.stride[1..], original.stride);
    }

    #[test]
    #[should_panic(expected = "disagrees with address walk")]
    fn linear_declared_rank_rejects_non_singleton_expansion() {
        let BsvIo::Stream(mut c) = fixtures().remove(0) else { panic!() };
        preserve_declared_linear_rank(&mut c, Some(&sym(&[2, 2, 1, 3])));
    }

    #[test]
    fn unified_address_stream_graph_units_and_shapes() {
        let fs = fixtures();
        let cs: Vec<_> = fs
            .iter()
            .map(|f| match f {
                BsvIo::Stream(c) => c,
                _ => unreachable!(),
            })
            .collect();
        assert_eq!(cs[0].shape, [2, 1, 3]); // no synthetic leading axis
        assert_eq!(
            cs[0].base,
            "(1 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8))"
        );
        assert_eq!(cs[0].bits, "fromInteger(256 * valueOf(SizeOf#(Scalar)))");
        assert!(cs[0].transposed);
        assert_eq!(cs[1].ragged, [true, false, false]);
        assert_eq!(cs[2].shape, [1, 2, 3]); // real leading singleton retained
        assert!(cs[2].start.contains("input_idx: 0, trigger_rank: 2"));
        assert_eq!(cs[3].base, "4096"); // already bytes, not file lines
        assert_eq!(cs[3].shape, [3, 2]);
        assert!(cs[3].start.contains("scale: (6 * fromInteger"));
        assert_eq!(cs[4].direction, "tagged Write {input_idx: 0}");
        assert_eq!(cs[5].base, "1099511627776"); // no legacy i32 narrowing
        assert!(cs[5].start.contains("input_idx: 1"));
        assert_eq!(cs[6].shape, [2, 1, 2, 3]); // physical shape from 32x48 / 16
        assert_eq!(cs[6].stride, ["(1 * 16)", "(1 * 16)", "0", "0"]);
        assert_eq!(cs[7].shape, [1, 3]); // metadata preserves scalar graph rank
        assert!(cs[8].shape.is_empty()); // actual scalar, one beat
        assert_eq!(cs[7].bits, "32");
        assert_eq!(cs[9].shape, [1, 2, 3]);
        assert!(cs[9].start.contains("row_stride: (32 * (6 * fromInteger"));
        assert_eq!(cs[10].base, "16384");
        assert_eq!(cs[10].shape, [4, 2, 3]); // 24 beats, not four
        assert_eq!(cs[10].stride[0], "2048");
        assert!(cs[10]
            .start
            .contains("row_stride: (65536 * (6 * fromInteger"));
        assert!(cs[10].start.contains("position_stride: (6 * fromInteger"));
        assert_eq!(
            &cs[1].ragged_extents.as_ref().unwrap()[..4],
            &[0, 3, u32::MAX, 4]
        );
    }

    #[test]
    fn unified_address_stream_dynamic_placeholders_preserve_axes() {
        // Constructing a dormant Atom does not start Symbolica's licensed
        // algebra engine. Lowering only inspects the SymTileDim variant.
        assert_eq!(
            dims(&[
                SymTileDim::Dynamic(symbolica::atom::Atom::new()),
                SymTileDim::Static(0),
                SymTileDim::Static(3)
            ]),
            [1, 0, 3]
        );
    }

    #[test]
    fn unified_address_stream_indexed_reference_preserves_trigger_rank() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let mut reader = nodes::AddressReaderRef::new(input, output, 507, 2, Scalar::FP32(0.));
        reader.tile_size = Some(tile());
        reader.tensor_shape_tiled = sym(&[0, 8, 8]);
        reader.out_shape_tiled = sym(&[0, 8, 8]);
        reader.stride_tiled = sym(&[0, 16, 1]);
        reader.bsv_random_base_byte = Some(4096);
        let id = reader.get_id();
        let graph: Vec<Box<dyn Node>> = vec![Box::new(reader)];
        let configs = collect(&graph, &[0], &HashMap::from([(output, 3)]),
            &HashMap::from([(input, 1)]), &HashMap::new(), 0, 16);
        let BsvIo::Stream(c) = &configs[&id] else { panic!("expected stream"); };
        assert_eq!(c.start,
            "tagged IndexedPulse {input_idx: 1, scale: (64 * fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8)), trigger_rank: 2}");
        assert_eq!(c.base, "(4096 + 0)");
        assert_eq!(c.shape, [0, 8, 8]);
        // Ordinary RandomAddressReader remains unmerged; only a reference
        // read inherits the stop ranks of its triggering tensor stream.
        let fs = fixtures();
        let BsvIo::Stream(random) = &fs[3] else { panic!("expected random stream"); };
        assert!(random.start.starts_with("tagged Address {"));
    }

    #[test]
    fn unified_address_stream_parser_preserves_random_byte_base() {
        use crate::proto_driver::proto_headers::step_perf_ir_proto as p;
        let scalar = p::DataType {
            r#type: Some(p::data_type::Type::U64(p::U64 {
                row_size: Some(p::u64::RowSize::RowStatic(1)),
                col_size: Some(p::u64::ColSize::ColStatic(1)),
            })),
        };
        let dtype = p::DataType {
            r#type: Some(p::data_type::Type::F32(p::F32 {
                row_size: Some(p::f32::RowSize::RowStatic(32)),
                col_size: Some(p::f32::ColSize::ColStatic(16)),
            })),
        };
        let op = |id, op_type| p::Operation {
            id,
            parallel_factor: 1,
            op_type: Some(op_type),
            ..Default::default()
        };
        let graph = p::ProgramGraph {
            operators: vec![
                op(
                    0,
                    p::operation::OpType::MetadataGen(p::MetadataGen {
                        dtype: Some(scalar),
                        tensor_shape_tiled: vec![1],
                        ..Default::default()
                    }),
                ),
                op(
                    1,
                    p::operation::OpType::RandomOffChipLoad(p::RandomOffChipLoad {
                        raddr_id: 0,
                        dtype: Some(dtype.clone()),
                        tile_row: 32,
                        tile_col: 16,
                        base_addr_byte: 0x80000000,
                        tensor_shape_tiled: vec![1, 1],
                        ..Default::default()
                    }),
                ),
                op(
                    2,
                    p::operation::OpType::OffChipStore(p::OffChipStore {
                        input_id: 1,
                        dtype: Some(dtype),
                        tile_row: 32,
                        tile_col: 16,
                        tensor_shape_tiled: vec![1, 1],
                        ..Default::default()
                    }),
                ),
            ],
            ..Default::default()
        };
        let nodes = crate::simple_step_perf_parser::parse_to_nodes_graph(&graph);
        let lowered = crate::compiler::passes::downtiler::Downtiler::downtile_heterogeneous(nodes, 16);
        let outputs = lowered
            .iter()
            .flat_map(|n| n.get_outputs().into_iter().map(|ch| (ch, 0)))
            .collect();
        let inputs = lowered
            .iter()
            .flat_map(|n| {
                n.get_inputs()
                    .into_iter()
                    .enumerate()
                    .map(|(i, ch)| (ch, i as u32))
            })
            .collect();
        let configs = collect(
            &lowered,
            &(0..lowered.len()).collect::<Vec<_>>(),
            &outputs,
            &inputs,
            &HashMap::new(),
            0,
            16,
        );
        let random = configs
            .values()
            .find_map(|c| match c {
                BsvIo::Stream(c) if c.file == 1 => Some(c),
                _ => None,
            })
            .unwrap();
        assert_eq!(random.base, "(2147483648 + 0)");
        assert!(random.start.starts_with("tagged IndexedPulse"));
        // Scalar metadata is not tensor-downtiled: each scalar st0
        // triggers the complete fixed-shape weight block.
        assert!(random.start.contains("trigger_rank: 0"));
        assert_eq!(random.shape, [0, 2, 1]);
    }

    #[test]
    fn unified_address_stream_parallel_transpose_uses_unsliced_stride() {
        let mut ar =
            nodes::AddressReader::new(ChannelID::new(), ChannelID::new(), 1, Scalar::FP32(0.));
        ar.tile_size = Some([SymTileDim::Static(32), SymTileDim::Static(64)]);
        ar.tensor_shape_tiled = sym(&[1, 1]);
        ar.out_shape_tiled = sym(&[1, 1]);
        ar.stride_tiled = sym(&[1, 1]);
        ar.ragged = vec![false, false];
        ar.transposed_read = true;
        ar.meta.parallel_factor = 2;
        let lowered = crate::compiler::passes::downtiler::Downtiler::downtile_heterogeneous(
            vec![Box::new(ar)],
            16,
        );
        let lane1 = lowered
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<nodes::AddressReader>())
            .find(|r| r.par_offset == 1)
            .unwrap();
        // The actual producer swaps axes before slicing the final axis.
        assert_eq!(dims(&lane1.stride_tiled)[3], 8);
        assert_eq!(
            parallel_base(
                lane1.par_offset,
                &lane1.stride_tiled,
                lane1.meta.parallel_factor,
                "128"
            ),
            "(4 * 128)"
        );
    }

    #[test]
    #[should_panic(expected = "narrow transposed beat")]
    fn unified_address_stream_rejects_lossy_narrow_transpose() {
        validate_transpose(true, &[16, 1], 16);
    }
}

/// Resolve file IDs at generation time; the hardware never opens a ragged file.
/// The mapping is explicit because graph nodes contain IDs, not host paths.
pub fn embed_ragged_extents(
    configs: &mut HashMap<usize, BsvIo>,
    files: &HashMap<i32, std::path::PathBuf>,
) {
    for cfg in configs.values_mut() {
        let BsvIo::Stream(c) = cfg else { continue };
        if c.ragged_file < 0 {
            continue;
        }
        let path = files.get(&c.ragged_file).unwrap_or_else(|| {
            panic!(
                "ragged file ID {} is unbound; set HWSIM_RAGGED_FILES to a JSON ID-to-path object",
                c.ragged_file
            )
        });
        let contents = std::fs::read_to_string(path)
            .unwrap_or_else(|e| panic!("ragged file {}: {e}", path.display()));
        c.ragged_extents = Some(parse_ragged_hex(&contents));
    }
}

fn parse_ragged_hex(contents: &str) -> Vec<u32> {
    let mut entries = Vec::new();
    for line in contents.lines() {
        let line = line.split("//").next().unwrap().split('#').next().unwrap();
        for word in line.split_whitespace() {
            entries.push(
                u32::from_str_radix(word.strip_prefix("0x").unwrap_or(word), 16).unwrap_or_else(
                    |_| panic!("ragged extent is not an unsigned 32-bit hex word: {word}"),
                ),
            );
        }
    }
    assert!(
        !entries.is_empty() && entries.len() <= 64,
        "ragged extent table must contain 1..=64 entries"
    );
    // Same i+1 defaults as Configs.bsv for unspecified entries.
    entries.extend((entries.len()..64).map(|i| (i + 1) as u32));
    entries
}

#[cfg(test)]
mod ragged_tests {
    use super::*;
    #[test]
    fn unified_address_stream_embeds_unsigned_ragged_hex() {
        let values = parse_ragged_hex("00000000\n00000003 // extent\nffffffff\n");
        assert_eq!(&values[..4], &[0, 3, u32::MAX, 4]);
        assert_eq!(values.len(), 64);
    }
    #[test]
    #[should_panic(expected = "unsigned 32-bit")]
    fn unified_address_stream_rejects_ragged_overflow() {
        parse_ragged_hex("100000000");
    }
}
