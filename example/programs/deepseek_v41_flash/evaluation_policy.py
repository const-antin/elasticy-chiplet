"""Explicit storage/graph contract for the unquantized BF16 evaluation.

This does not change arithmetic or infer traffic from tensor carrier dtypes.
FP32 reference carriers and accumulator precision may remain unchanged.
"""
from dataclasses import dataclass
from math import isfinite

BF16_VARIANT = "bf16_no_quantization"
LEGACY_VARIANT = "legacy_quantized"
EXCLUDED_FIELDS = frozenset(("round_e4m3", "block_quantize"))
STORAGE_BYTES = {"bf16": 2, "u64": 8, "i64": 8, "u32": 4, "i32": 4}


def variant_metadata(variant=BF16_VARIANT):
    if variant not in (BF16_VARIANT, LEGACY_VARIANT):
        raise ValueError(f"Unknown evaluation variant: {variant}")
    return {
        "evaluation_variant": variant,
        "quantization_operators_bypassed": (
            ["RoundE4M3", "BlockQuantize"] if variant == BF16_VARIANT else []
        ),
        "floating_storage_dtype": "bf16" if variant == BF16_VARIANT else "legacy",
        "floating_storage_bytes": 2 if variant == BF16_VARIANT else None,
        "quantization_scale_bytes": 0 if variant == BF16_VARIANT else None,
        "integer_indices_and_addresses": "unchanged",
        "accumulation_precision": "unchanged",
        "traffic_byte_basis": "declared BF16/integer memory ABI, not compact simulator payload bits",
        "prior_variant_results_reusable_without_revalidation": False,
    }


def excluded_quantizers(message):
    """Inspect actual populated protobuf fields, including nested functions."""
    found = []

    def visit(current, path):
        for field, value in current.ListFields():
            name = f"{path}.{field.name}" if path else field.name
            if field.name in EXCLUDED_FIELDS:
                found.append(name)
            if field.message_type is None:
                continue
            if field.is_repeated:
                for index, item in enumerate(value):
                    visit(item, f"{name}[{index}]")
            else:
                visit(value, name)

    visit(message, "")
    return found


def assert_bf16_graph(message):
    found = excluded_quantizers(message)
    if found:
        raise ValueError(f"BF16 graph still contains quantizers: {found}")
    return {"evaluation_variant": BF16_VARIANT,
            "excluded_operator_count": 0, "serialized_graph_checked": True}


@dataclass(frozen=True)
class Traffic:
    """One disjoint stream/accounting region, from address-level audit.

    required_elements counts the useful workload, independent of padding.
    transferred_bytes comes from actual physical transfer widths and counts;
    it includes padding and rereads. It must not use FP4/FP8 scale factors.
    Integer widths must be supplied explicitly, never converted to BF16.
    """
    name: str
    direction: str
    dtype: str
    required_elements: int
    transferred_bytes: int

    @classmethod
    def from_transfers(cls, name, direction, dtype, required_elements, *,
                       data_beats, storage_elements_per_beat):
        """Convert accepted memory transfers using the declared memory ABI.

        A 16x16 BF16 data beat is 512 bytes even if a control-only simulator
        uses compact placeholder bits. Scalar/index beats must use their own
        declared lane counts and integer widths. Configuration/End tokens are
        not data beats. Callers must bind these counts to an address audit.
        """
        if dtype not in STORAGE_BYTES:
            raise ValueError(f"Unsupported BF16-variant dtype: {dtype}")
        if (type(data_beats) is not int or data_beats < 0
                or type(storage_elements_per_beat) is not int
                or storage_elements_per_beat <= 0):
            raise ValueError("Nonnegative beat count and positive ABI lane count required")
        row = cls(name, direction, dtype, required_elements,
                  data_beats * storage_elements_per_beat * STORAGE_BYTES[dtype])
        row.useful_bytes
        return row

    @property
    def useful_bytes(self):
        if self.dtype not in STORAGE_BYTES:
            raise ValueError(f"{self.name}: unsupported BF16-variant dtype {self.dtype}")
        if self.direction not in ("read", "write"):
            raise ValueError("direction must be read or write")
        if (type(self.required_elements) is not int or self.required_elements < 0
                or type(self.transferred_bytes) is not int or self.transferred_bytes < 0):
            raise ValueError("Traffic counts must be nonnegative integers")
        useful = self.required_elements * STORAGE_BYTES[self.dtype]
        if self.transferred_bytes < useful:
            raise ValueError(f"{self.name}: physical traffic below required BF16/integer bytes")
        return useful


def bandwidth_report(streams, *, cycles, read_bytes_per_cycle,
                     write_bytes_per_cycle=None):
    """Separate useful read roofline from actual read/write bus utilization.

    Bandwidth is in bytes/cycle for the whole design. Unknown write bandwidth
    produces no write-utilization claim. No compute roofline is inferred.
    """
    streams = list(streams)
    if type(cycles) is not int or cycles <= 0:
        raise ValueError("Positive measured cycle count required")
    if len({s.name for s in streams}) != len(streams):
        raise ValueError("Stream accounting regions must be uniquely named")
    for bandwidth in (read_bytes_per_cycle, write_bytes_per_cycle):
        if bandwidth is not None and (not isfinite(bandwidth) or bandwidth <= 0):
            raise ValueError("Positive finite measured bandwidth required")
    if read_bytes_per_cycle is None:
        raise ValueError("Read bandwidth required")
    result = {"evaluation_variant": BF16_VARIANT, "cycles": cycles,
              "quantization_scale_bytes": 0}
    for direction, bandwidth in (
        ("read", read_bytes_per_cycle), ("write", write_bytes_per_cycle)
    ):
        rows = [s for s in streams if s.direction == direction]
        useful = sum(s.useful_bytes for s in rows)
        actual = sum(s.transferred_bytes for s in rows)
        result[direction] = {
            "useful_bytes": useful, "physical_bytes": actual,
            "padding_reread_and_transfer_overhead_bytes": actual - useful,
            "bandwidth_bytes_per_cycle": bandwidth,
            "useful_memory_roofline_cycles": useful / bandwidth if bandwidth else None,
            "useful_memory_roofline_utilization": useful / (cycles * bandwidth) if bandwidth else None,
            "physical_bandwidth_utilization": actual / (cycles * bandwidth) if bandwidth else None,
        }
    # Validate even a misspelled direction, which would otherwise be filtered out.
    for stream in streams:
        stream.useful_bytes
    return result
