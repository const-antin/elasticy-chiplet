# Metadata stop-level correction

Reference-model contract: `hwsim/src/hwsim/passes/prepack_df_sim.rs:989` lowers
metadata to LinearAddressReader; `hwsim/src/hwsim/hwsim-df/operators/address_readers.rs:129`
counts completed trailing dimensions. Shape [32,1,1] produces st2 on entries0–30,
st3 on entry31, then End. The preceding 4/3 implementation fails at entry0.

The focused generator test passes after the one-line correction. The production
IO -> Flatten(rank3) -> Broadcast pipeline also passes exact32 values, all st2,
and one End per branch under independent backpressure. These checks cover scalar
metadata shape [32,1,1], not arbitrary tensor shapes or layer arithmetic.

Patch applies to the frozen `build/gh18-selfloop-full` source, which already has
the configured-length End fix and internal-token retirement fix. Full integration
with the new marker correction is pending. Logs are gzip-compressed; manifest
hashes identify uncompressed bytes.
