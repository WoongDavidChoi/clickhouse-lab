# 4. Query Performance

Load 50 million rows and see what makes queries fast.

## At a glance

```text
hs.events: 50 million rows, ORDER BY (country, event_type, event_time)

Filter: country='KR' AND event_type='purchase'  → reads only the granules it needs
Filter: user_id=777                             → reads almost everything
Filter: user_id=777 with a projection           → reads a copy stored in user_id order
```

| Query | Rows read | Median of 5 runs |
|---|---|---|
| Filter on the sorting key | 1,147,380 | 14 ms |
| Filter on another column | 49,999,500 | 30 ms |
| Filter on another column, with a projection | 458,752 | 15 ms |

## 4-1. Load 50 million rows

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.events
(
    event_time  DateTime('UTC'),
    user_id     UInt32,
    country     LowCardinality(String),
    event_type  LowCardinality(String),
    url         String,
    duration_ms UInt32,
    revenue     Decimal(10, 2)
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(event_time)
ORDER BY (country, event_type, event_time);
SQL
time ch <<'SQL'
INSERT INTO hs.events
SELECT toDateTime('2026-01-01 00:00:00', 'UTC') + intDiv(number * 31536000, 50000000),
       cityHash64(number, 1) % 1000000,
       ['KR','US','JP','DE','FR','GB','IN','BR'][1 + cityHash64(number, 2) % 8],
       ['view','view','view','view','view','view','click','click','cart','purchase'][1 + cityHash64(number, 3) % 10] AS et,
       concat('/product/', toString(cityHash64(number, 4) % 10000)),
       50 + cityHash64(number, 5) % 3000,
       if(et = 'purchase', (100 + cityHash64(number, 6) % 50000) / 100, 0)
FROM numbers_mt(50000000);
SQL
```

**Output**

```text
real	0m11.110s
user	0m0.050s
sys	0m0.042s
```

**Explanation**

Generating and inserting 50 million rows took about 11 seconds. The values come from `cityHash64`, so running it again produces the same data.

`numbers_mt` generates numbers with several threads. The `user` and `sys` times are short because the server did the work, not the client.

## 4-2. Wait for background merges to finish

**Input**

```bash
idle=0
for i in $(seq 300); do
  if [[ $(clickhouse-client -q "SELECT count() FROM system.merges WHERE database='hs'") == 0 ]]; then idle=$((idle+1)); else idle=0; fi
  [[ $idle -ge 3 ]] && break
  sleep 1
done
echo "idle checks in a row: $idle"
ch -q "SELECT count() AS active_parts, sum(rows) AS total_rows, formatReadableSize(sum(data_uncompressed_bytes)) AS raw, formatReadableSize(sum(data_compressed_bytes)) AS compressed FROM system.parts WHERE database='hs' AND table='events' AND active"
```

**Output**

```text
idle checks in a row: 3
   ┌─active_parts─┬─total_rows─┬─raw──────┬─compressed─┐
1. │           57 │   50000000 │ 2.00 GiB │ 766.50 MiB │
   └──────────────┴────────────┴──────────┴────────────┘
```

**Explanation**

This waits for merges to end so that they do not affect the measurements. It continues after three checks in a row find no running merge.

The data shrank from 2.00 GiB to 766.50 MiB, in 57 active parts.

## 4-3. Aggregate the whole table

**Input**

```bash
ch --time -q "SELECT country, count() AS events, uniq(user_id) AS users, sum(revenue) AS revenue FROM hs.events GROUP BY country ORDER BY revenue DESC"
```

**Output**

```text
   ┌─country─┬──events─┬───users─┬──────revenue─┐
1. │ US      │ 6253867 │ 1000032 │ 157126965.37 │ -- 157.13 million
2. │ GB      │ 6245376 │ 1000176 │ 157054325.84 │ -- 157.05 million
3. │ JP      │ 6246726 │  999978 │ 156822048.12 │ -- 156.82 million
4. │ IN      │ 6252068 │  999990 │ 156726043.35 │ -- 156.73 million
5. │ KR      │ 6250121 │  999856 │  156709673.8 │ -- 156.71 million
6. │ DE      │ 6250124 │ 1000259 │ 156669952.33 │ -- 156.67 million
7. │ FR      │ 6251211 │  999939 │ 156634934.03 │ -- 156.63 million
8. │ BR      │ 6250507 │ 1000259 │ 156164258.35 │ -- 156.16 million
   └─────────┴─────────┴─────────┴──────────────┘
0.209
```

**Explanation**

Aggregating 50 million rows took about 0.21 seconds. ClickHouse reads only the columns it needs and splits the work across 4 CPUs.

`uniq` returns an **estimate**. There are at most 1,000,000 users, yet some results are slightly higher, such as 1,000,259.

## 4-4. Compare a key filter with a non-key filter

**Input**

```bash
run() { clickhouse-client --use_query_condition_cache 0 --log_comment "$1" -q "$2"; }
for i in 1 2 3 4 5; do
  run hs_key    "SELECT count(), sum(duration_ms) FROM hs.events WHERE country='KR' AND event_type='purchase'"
  run hs_nonkey "SELECT count(), sum(duration_ms) FROM hs.events WHERE user_id=777"
done | sort | uniq -c
ch <<'SQL'
SYSTEM FLUSH LOGS query_log;
SELECT log_comment AS query, count() AS runs, any(read_rows) AS read_rows, formatReadableSize(any(read_bytes)) AS read_bytes, median(query_duration_ms) AS median_ms
FROM system.query_log WHERE type='QueryFinish' AND log_comment IN ('hs_key','hs_nonkey') AND event_time > now() - 120 GROUP BY query ORDER BY query;
SQL
```

**Output**

```text
      5 624236	966494310
      5 62	87367
   ┌─query─────┬─runs─┬─read_rows─┬─read_bytes─┬─median_ms─┐
1. │ hs_key    │    5 │   1147380 │ 6.57 MiB   │        14 │
2. │ hs_nonkey │    5 │  49999500 │ 191.77 MiB │        30 │
   └───────────┴──────┴───────────┴────────────┴───────────┘
```

**Explanation**

`hs_key` read about 2.3% of the rows, while `hs_nonkey` read almost all of them. That is about 44 times more rows but only about twice the time, because a full scan here touches just a few small numeric columns. The gap matters more with larger data or many concurrent queries.

The query condition cache is off so that repeated runs get no help from it. The `5` from `uniq -c` means all five runs returned the same result.

## 4-5. Check index use with EXPLAIN

**Input**

```bash
clickhouse-client --format TSVRaw -q "EXPLAIN indexes=1 SELECT count(), sum(duration_ms) FROM hs.events WHERE country='KR' AND event_type='purchase' AND event_time >= '2026-12-01'"
echo ----------------
clickhouse-client --format TSVRaw -q "EXPLAIN indexes=1 SELECT count(), sum(duration_ms) FROM hs.events WHERE user_id=777"
```

**Output**

```text
Output: count(), sum(duration_ms)

Aggregating
│  Keys:
│  Aggregates: count(), sum(duration_ms)
│  Skip merging: 0
└──ReadFromMergeTree (hs.events)
      Read type: Default
      Parts: 4 | Granules: 10
      Output: duration_ms
      Prewhere filter
      Prewhere filter column:  country = 'KR' AND event_type = 'purchase' AND event_time >= '2026-12-01'
      Indexes:
        Min-Max
          Keys:
            event_time
          Condition: (event_time in [1796083200, +Inf))
          Parts: 4/57
          Granules: 520/6122
        Partition
          Keys:
            toYYYYMM(event_time)
          Condition: (toYYYYMM(event_time) in [202612, +Inf))
          Parts: 4/4
          Granules: 520/520
        PrimaryKey
          Keys:
            country
            event_type
            event_time
          Condition: and((event_time in [1796083200, +Inf)), and((event_type in ['purchase', 'purchase']), (country in ['KR', 'KR'])))
          Parts: 4/4
          Granules: 10/520
          Search Algorithm: binary search
        Ranges: 4
----------------
Output: count(), sum(duration_ms)

Aggregating
│  Keys:
│  Aggregates: count(), sum(duration_ms)
│  Skip merging: 0
└──ReadFromMergeTree (hs.events)
      Read type: Default
      Parts: 56 | Granules: 6121
      Output: duration_ms
      Prewhere filter
      Prewhere filter column:  user_id = 777
      Indexes:
        Min-Max
          Condition: true
          Parts: 57/57
          Granules: 6122/6122
        Partition
          Condition: true
          Parts: 57/57
          Granules: 6122/6122
        Statistics
          Keys:
            user_id
          Parts: 56/57
          Granules: 6121/6122
        PrimaryKey
          Condition: true
          Parts: 56/56
          Granules: 6121/6121
        Ranges: 56
```

**Explanation**

Look at `Parts` and `Granules`, shown as `selected/total`.

- **First query:** the date filter cut 6,122 granules to 520, and the primary key cut those to **10**.
- **Second query:** the primary key `Condition` is `true`, which means the index could not help. Statistics skipped one part, and the other 6,121 granules are read.

When a query is slow, run this first to see whether it uses the index.

## 4-6. Speed up another filter with a projection

**Input**

```bash
time ch <<'SQL'
ALTER TABLE hs.events ADD PROJECTION by_user (SELECT user_id, event_time, event_type, duration_ms ORDER BY user_id);
ALTER TABLE hs.events MATERIALIZE PROJECTION by_user SETTINGS mutations_sync = 2;
SQL
for i in 1 2 3 4 5; do run hs_projection "SELECT count(), sum(duration_ms) FROM hs.events WHERE user_id=777"; done | sort | uniq -c
ch <<'SQL'
SYSTEM FLUSH LOGS query_log;
SELECT log_comment AS query, any(read_rows) AS read_rows, median(query_duration_ms) AS median_ms, any(projections) AS used_projection
FROM system.query_log WHERE type='QueryFinish' AND log_comment IN ('hs_nonkey','hs_projection') AND event_time > now() - 600 GROUP BY query ORDER BY query;
SELECT formatReadableSize(sum(bytes_on_disk)) AS projection_size FROM system.projection_parts WHERE database='hs' AND table='events' AND active;
SQL
```

**Output**

```text
real	0m2.835s
user	0m0.025s
sys	0m0.026s
      5 62	87367
   ┌─query─────────┬─read_rows─┬─median_ms─┬─used_projection───────┐
1. │ hs_nonkey     │  49999500 │        30 │ []                    │
2. │ hs_projection │    458752 │        15 │ ['hs.events.by_user'] │
   └───────────────┴───────────┴───────────┴───────────────────────┘
   ┌─projection_size─┐
1. │ 477.97 MiB      │
   └─────────────────┘
```

**Explanation**

A projection stores another copy of the data in `user_id` order. ClickHouse chose it automatically, **with no change to the query** (`used_projection`).

- Rows read: 49,999,500 → 458,752
- Median time: 30 ms → 15 ms
- Cost: 477.97 MiB more disk. INSERTs must write it too, so loading can be slower.

`MATERIALIZE PROJECTION` applies it to existing data. Without it, only newly inserted data gets the projection.

## 4-7. Compare exact and approximate counts

**Input**

```bash
ch --time -q "SELECT uniqExact(user_id, toDate(event_time)) AS exact FROM hs.events"
ch --time -q "SELECT uniq(user_id, toDate(event_time)) AS approx FROM hs.events"
```

**Output**

```text
   ┌────exact─┐
1. │ 46725391 │ -- 46.73 million
   └──────────┘
1.397
   ┌───approx─┐
1. │ 46744372 │ -- 46.74 million
   └──────────┘
0.281
```

**Explanation**

Each query was timed once.

| Function | Time | Result |
|---|---|---|
| `uniqExact` | 1.397 s | 46,725,391 |
| `uniq` | 0.281 s | 46,744,372 (about 0.04% off) |

`uniqExact` must remember every value, so it also used 1.78 GiB of memory (9-5). Where a small error is acceptable, such as on a dashboard, use `uniq`.

## 4-8. Show monthly changes with a window function

**Input**

```bash
ch -q "SELECT month, revenue, revenue - lagInFrame(revenue, 1, revenue) OVER (ORDER BY month ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING) AS diff FROM (SELECT toStartOfMonth(event_time) AS month, sum(revenue) AS revenue FROM hs.events GROUP BY month) ORDER BY month"
```

**Output**

```text
    ┌──────month─┬──────revenue─┬────────diff─┐
 1. │ 2026-01-01 │ 106130272.44 │           0 │
 2. │ 2026-02-01 │  96264764.99 │ -9865507.45 │ -- -9.87 million
 3. │ 2026-03-01 │  106612678.8 │ 10347913.81 │ -- 10.35 million
 4. │ 2026-04-01 │ 103336883.24 │ -3275795.56 │ -- -3.28 million
 5. │ 2026-05-01 │ 106750048.99 │  3413165.75 │ -- 3.41 million
 6. │ 2026-06-01 │ 102888234.01 │ -3861814.98 │ -- -3.86 million
 7. │ 2026-07-01 │ 106446552.02 │  3558318.01 │ -- 3.56 million
 8. │ 2026-08-01 │ 106443940.71 │    -2611.31 │
 9. │ 2026-09-01 │  102800153.8 │ -3643786.91 │ -- -3.64 million
10. │ 2026-10-01 │ 106507521.51 │  3707367.71 │ -- 3.71 million
11. │ 2026-11-01 │ 103297007.64 │ -3210513.87 │ -- -3.21 million
12. │ 2026-12-01 │ 106430143.04 │   3133135.4 │ -- 3.13 million
    └────────────┴──────────────┴─────────────┘
```

**Explanation**

`lagInFrame(revenue, 1, revenue)` returns the previous month's value. January has no previous month, so it uses its own value and the difference is 0. February is lowest because it has fewer days.

---

[Previous](03-storage.md) | [Index](README.md) | [Next](05-engines.md)
