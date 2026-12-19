# 3. Storage

See how parts, partitions, merges, and compression work.

## At a glance

```text
INSERT ─▶ 202611_1_1_0 ─┐
                        ├─ merge ─▶ 202611_1_2_1
INSERT ─▶ 202611_2_2_0 ─┘
INSERT ─▶ 202612_3_3_0   (never merges with another partition)
```

A part name means `partition_minblock_maxblock_level`. `202611_1_2_1` covers blocks 1 to 2 of the November 2026 partition and has been merged once.

## 3-1. See that each INSERT creates a part

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.parts_demo (d Date, id UInt32, v String) ENGINE = MergeTree PARTITION BY toYYYYMM(d) ORDER BY id;
SYSTEM STOP MERGES hs.parts_demo;
INSERT INTO hs.parts_demo SELECT '2026-11-01', number, 'a' FROM numbers(1000);
INSERT INTO hs.parts_demo SELECT '2026-11-02', number, 'b' FROM numbers(1000);
INSERT INTO hs.parts_demo SELECT '2026-12-01', number, 'c' FROM numbers(1000);
SELECT partition, name, rows, level, active FROM system.parts WHERE database='hs' AND table='parts_demo' ORDER BY name;
SQL
```

**Output**

```text
   ┌─partition─┬─name─────────┬─rows─┬─level─┬─active─┐
1. │ 202611    │ 202611_1_1_0 │ 1000 │     0 │      1 │
2. │ 202611    │ 202611_2_2_0 │ 1000 │     0 │      1 │
3. │ 202612    │ 202612_3_3_0 │ 1000 │     0 │      1 │
   └───────────┴──────────────┴──────┴───────┴────────┘
```

**Explanation**

Three INSERTs created three parts. Merges were paused so that you can see them.

**Inserting one row at a time creates too many parts. Queries slow down, and eventually INSERTs are rejected.** Insert thousands of rows or more at a time, or use asynchronous inserts (`async_insert`).

## 3-2. Merge the parts

**Input**

```bash
ch <<'SQL'
SYSTEM START MERGES hs.parts_demo;
OPTIMIZE TABLE hs.parts_demo FINAL;
SELECT partition, name, rows, level, active FROM system.parts WHERE database='hs' AND table='parts_demo' ORDER BY active DESC, name;
SQL
```

**Output**

```text
   ┌─partition─┬─name─────────┬─rows─┬─level─┬─active─┐
1. │ 202611    │ 202611_1_2_1 │ 2000 │     1 │      1 │
2. │ 202612    │ 202612_3_3_1 │ 1000 │     1 │      1 │
3. │ 202611    │ 202611_1_1_0 │ 1000 │     0 │      0 │
4. │ 202611    │ 202611_2_2_0 │ 1000 │     0 │      0 │
5. │ 202612    │ 202612_3_3_0 │ 1000 │     0 │      0 │
   └───────────┴──────────────┴──────┴───────┴────────┘
```

**Explanation**

The two November parts became one part with 2,000 rows. The old parts now have `active = 0` and are deleted automatically a little later.

Merges normally run on their own. `OPTIMIZE ... FINAL` rewrites parts and is expensive, so do not use it routinely on large tables.

## 3-3. Look at the files in a part

**Input**

```bash
P=$(clickhouse-client -q "SELECT path FROM system.parts WHERE database='hs' AND table='parts_demo' AND active ORDER BY name LIMIT 1")
echo "$P"; ls -l "$P"
```

**Output**

```text
/var/lib/clickhouse/store/c2b/c2bb4084-0e1c-4930-96d6-823b5642c506/202611_1_2_1/
total 56
-rw-r----- 1 clickhouse clickhouse  372 Dec 18 19:34 checksums.txt
-rw-r----- 1 clickhouse clickhouse  147 Dec 18 19:34 columns_substreams.txt
-rw-r----- 1 clickhouse clickhouse   69 Dec 18 19:34 columns.txt
-rw-r----- 1 clickhouse clickhouse    4 Dec 18 19:34 count.txt
-rw-r----- 1 clickhouse clickhouse 4206 Dec 18 19:34 data.bin
-rw-r----- 1 clickhouse clickhouse   70 Dec 18 19:34 data.cmrk4
-rw-r----- 1 clickhouse clickhouse   10 Dec 18 19:34 default_compression_codec.txt
-rw-r----- 1 clickhouse clickhouse    1 Dec 18 19:34 metadata_version.txt
-rw-r----- 1 clickhouse clickhouse    4 Dec 18 19:34 minmax_d.idx
-rw-r----- 1 clickhouse clickhouse    4 Dec 18 19:34 partition.dat
-rw-r----- 1 clickhouse clickhouse   42 Dec 18 19:34 primary.cidx
-rw-r----- 1 clickhouse clickhouse  399 Dec 18 19:34 serialization.json
-rw-r----- 1 clickhouse clickhouse 2311 Dec 18 19:34 statistics.packed
```

**Explanation**

Each part is one folder.

| File | Contents |
|---|---|
| `data.bin` | Compressed data |
| `data.cmrk4` | Positions of the granules |
| `primary.cidx` | Primary key index |
| `minmax_d.idx` | Minimum and maximum of the partition column `d` |
| `checksums.txt` | Values for detecting corruption |

This part is small, so all columns share one `data.bin` (Compact format). Larger parts use separate files for each column (Wide format).

## 3-4. Drop a whole partition

**Input**

```bash
ch <<'SQL'
ALTER TABLE hs.parts_demo DROP PARTITION 202611;
SELECT toYYYYMM(d) AS month, count() FROM hs.parts_demo GROUP BY month;
SQL
```

**Output**

```text
   ┌──month─┬─count()─┐
1. │ 202612 │    1000 │
   └────────┴─────────┘
```

**Explanation**

All November data is gone in one step and only December remains. This is fast because whole parts are removed instead of individual rows. It suits jobs such as deleting old logs by month.

## 3-5. Compare compression codecs

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.codec_demo
(
    ts_lz4    DateTime CODEC(LZ4),
    ts_zstd   DateTime CODEC(ZSTD(1)),
    ts_delta  DateTime CODEC(Delta, ZSTD(1)),
    st_string String CODEC(LZ4),
    st_lowcard LowCardinality(String) CODEC(LZ4)
) ENGINE = MergeTree ORDER BY tuple();
INSERT INTO hs.codec_demo
SELECT toDateTime('2026-01-01 00:00:00') + number AS t, t, t,
       ['pending','paid','shipped','cancelled'][1 + cityHash64(number) % 4] AS s, s
FROM numbers(5000000);
OPTIMIZE TABLE hs.codec_demo FINAL;
SELECT name, compression_codec AS codec, formatReadableSize(data_compressed_bytes) AS compressed,
       formatReadableSize(data_uncompressed_bytes) AS raw, round(data_uncompressed_bytes / data_compressed_bytes, 1) AS ratio
FROM system.columns WHERE database='hs' AND table='codec_demo';
SQL
```

**Output**

```text
   ┌─name───────┬─codec────────────────────┬─compressed─┬─raw───────┬─ratio─┐
1. │ ts_lz4     │ CODEC(LZ4)               │ 19.16 MiB  │ 19.07 MiB │     1 │
2. │ ts_zstd    │ CODEC(ZSTD(1))           │ 12.71 MiB  │ 19.07 MiB │   1.5 │
3. │ ts_delta   │ CODEC(Delta(4), ZSTD(1)) │ 21.52 KiB  │ 19.07 MiB │ 907.7 │
4. │ st_string  │ CODEC(LZ4)               │ 18.45 MiB  │ 70.34 MiB │   3.8 │
5. │ st_lowcard │ CODEC(LZ4)               │ 2.73 MiB   │ 4.79 MiB  │   1.8 │
   └────────────┴──────────────────────────┴────────────┴───────────┴───────┘
```

**Explanation**

The same timestamps take from 19.16 MiB down to 21.52 KiB, depending on the codec.

- `Delta` stores only the difference from the previous value. Here the values always grow by 1, which is the **best possible case**, so the ratio is 907.7. Expect less with real data.
- `LowCardinality` cut the same strings from 18.45 MiB to 2.73 MiB. Compare `compressed`, not `ratio`, because the data is already smaller before compression (70.34 → 4.79 MiB).

---

[Previous](02-tables.md) | [Index](README.md) | [Next](04-performance.md)
