# Address-stream throughput and credit regressions

Run from the elasticy repository with `bsc` and a C++ compiler on PATH:

```sh
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test AddressStreamThroughput
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test AddressStreamThroughput --plusarg backpressure
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test IOReadCreditPrefetch
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test IOWriteCreditPrefetch
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test IOReadCreditAccounting
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test AddressStreamCancel
python3 sim/dam/tests/io_credit/run.py --build-dir /tmp/io-tests --test AddressStreamCancel --plusarg early-cancel
```

Optionally pass `--bsv-seed PATH_TO_COMPATIBLE_BSV_CACHE` to accelerate dependency compilation. Tests use GRID_N=2 and four-bit scalars; BSC checks source dependencies when using a seed. Reuse the build directory to avoid redundant dependency copies.

`AddressStreamThroughput` checks 17 read/write cases: self-started, pulse, address, KV, last-only KV, ragged, transpose, indexed pulse, and repeated writes within a controlled address. Every case must issue 128 requests in 127 cycles; reads must also deliver 128 tiles in 127 cycles despite five cycles of memory latency. Controlled cases use back-to-back one- or two-beat commands and varying stop metadata. It checks addresses, data masking, asymmetric transpose data, response order, stops, and End. The backpressure variant stalls memory responses, write acceptance, and read output; held output must remain stable.

`IOReadCreditPrefetch` uses the real reader, file adapter, and sampled credit hub. `IOWriteCreditPrefetch` uses the real writer and a one-credit-per-cycle hub. Each must transfer 1,024 tiles with a 1,023-cycle first-to-last span. The serialized reader previously required 3,069 cycles even with early credit refill. Test boundary FIFOs match the production pipeline FIFOs.

`IOReadCreditAccounting` delays the first response, pauses output consumption, and reconfigures between two 64-tile streams. It checks address/payload order, request/response counts, grants before spending, bounded late grants, and credit preservation across reconfiguration.

`AddressStreamCancel` withholds output acknowledgements, delays memory responses, then cancels the stream. Accepted reads must have reserved response capacity so they can drain before reconfiguration without requiring downstream progress. The replacement stream must contain only its own data and stream ID.
