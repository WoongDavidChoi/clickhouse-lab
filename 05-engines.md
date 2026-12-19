# 5. Table Engines

Compare engines that deduplicate or add up rows during merges.

## At a glance

| Engine | What a merge does to rows with the same key | Good for |
|---|---|---|
| ReplacingMergeTree | Keeps only the latest version | Deduplication, current state |
| SummingMergeTree | Adds up the numbers | Daily totals |
| AggregatingMergeTree | Combines partial aggregation states | Unique users, averages |
| CollapsingMergeTree | Cancels `+1` rows with `-1` rows | State that changes often |

> **For all of them:** there is no guarantee of when a merge will happen. For correct results, also use `FINAL` or `GROUP BY` in your queries.

## 5-1. ReplacingMergeTree: keep the latest row

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.users_rmt (id UInt32, name String, ver UInt32) ENGINE = ReplacingMergeTree(ver) ORDER BY id;
SYSTEM STOP MERGES hs.users_rmt;
INSERT INTO hs.users_rmt VALUES (1,'kim',1),(2,'lee',1);
INSERT INTO hs.users_rmt VALUES (1,'kim-new',2);
SELECT 'plain' AS mode, * FROM hs.users_rmt ORDER BY id, ver;
SELECT 'FINAL' AS mode, * FROM hs.users_rmt FINAL ORDER BY id;
SQL
```

**Output**

```text
   ┌─mode──┬─id─┬─name────┬─ver─┐
1. │ plain │  1 │ kim     │   1 │
2. │ plain │  1 │ kim-new │   2 │
3. │ plain │  2 │ lee     │   1 │
   └───────┴────┴─────────┴─────┘
   ┌─mode──┬─id─┬─name────┬─ver─┐
1. │ FINAL │  1 │ kim-new │   2 │
2. │ FINAL │  2 │ lee     │   1 │
   └───────┴────┴─────────┴─────┘
```

**Explanation**

A plain query shows `id = 1` twice. With `FINAL`, only the row with the higher `ver` appears. `FINAL` resolves unmerged rows while the query runs.

## 5-2. Check the result after a merge

**Input**

```bash
ch <<'SQL'
SYSTEM START MERGES hs.users_rmt;
OPTIMIZE TABLE hs.users_rmt FINAL;
SELECT * FROM hs.users_rmt ORDER BY id;
SQL
```

**Output**

```text
   ┌─id─┬─name────┬─ver─┐
1. │  1 │ kim-new │   2 │
2. │  2 │ lee     │   1 │
   └────┴─────────┴─────┘
```

**Explanation**

After the merge, even a query without `FINAL` returns one row. You normally cannot know when a merge will happen, so use `FINAL` when you need exact results.

## 5-3. SummingMergeTree: add up numbers with the same key

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.daily_sum (d Date, country LowCardinality(String), orders UInt64, amount Decimal(12,2)) ENGINE = SummingMergeTree ORDER BY (d, country);
INSERT INTO hs.daily_sum VALUES ('2026-12-01','KR',1,10),('2026-12-01','US',1,5);
INSERT INTO hs.daily_sum VALUES ('2026-12-01','KR',2,30);
OPTIMIZE TABLE hs.daily_sum FINAL;
SELECT * FROM hs.daily_sum ORDER BY d, country;
SQL
```

**Output**

```text
   ┌──────────d─┬─country─┬─orders─┬─amount─┐
1. │ 2026-12-01 │ KR      │      3 │     40 │
2. │ 2026-12-01 │ US      │      1 │      5 │
   └────────────┴─────────┴────────┴────────┘
```

**Explanation**

For KR on December 1, orders became 1 + 2 = 3 and the amount became 10 + 30 = 40. In real queries, also use `sum()` with `GROUP BY` so that results are correct before a merge.

## 5-4. AggregatingMergeTree: store partial aggregation states

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.uniq_agg (d Date, users AggregateFunction(uniq, UInt32), avg_ms AggregateFunction(avg, UInt32)) ENGINE = AggregatingMergeTree ORDER BY d;
INSERT INTO hs.uniq_agg SELECT '2026-12-01', uniqState(toUInt32(number)), avgState(toUInt32(100)) FROM numbers(0, 1000);
INSERT INTO hs.uniq_agg SELECT '2026-12-01', uniqState(toUInt32(number)), avgState(toUInt32(200)) FROM numbers(500, 1000);
SELECT d, uniqMerge(users) AS users, avgMerge(avg_ms) AS avg_ms FROM hs.uniq_agg GROUP BY d;
SQL
```

**Output**

```text
   ┌──────────d─┬─users─┬─avg_ms─┐
1. │ 2026-12-01 │  1500 │    150 │
   └────────────┴───────┴────────┘
```

**Explanation**

Users 0–999 and 500–1499 were inserted separately. The 500 users in both batches were counted once, giving 1,500. This works because the table stores **partial states**, not final numbers.

Use the functions in pairs: `uniqState` to write and `uniqMerge` to read.

## 5-5. CollapsingMergeTree: cancel an old row

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.cart (user_id UInt32, items UInt32, sign Int8) ENGINE = CollapsingMergeTree(sign) ORDER BY user_id;
INSERT INTO hs.cart VALUES (1, 3, 1);
INSERT INTO hs.cart VALUES (1, 3, -1), (1, 5, 1);
SELECT user_id, sum(items * sign) AS items FROM hs.cart GROUP BY user_id HAVING sum(sign) > 0;
SELECT 'FINAL' AS mode, * FROM hs.cart FINAL;
SQL
```

**Output**

```text
   ┌─user_id─┬─items─┐
1. │       1 │     5 │
   └─────────┴───────┘
   ┌─mode──┬─user_id─┬─items─┬─sign─┐
1. │ FINAL │       1 │     5 │    1 │
   └───────┴─────────┴───────┴──────┘
```

**Explanation**

To change the cart from 3 items to 5, the old row was cancelled with `sign = -1` and a new row was added. Both the sum and `FINAL` return 5. To cancel a row, you must know its exact old values.

---

[Previous](04-performance.md) | [Index](README.md) | [Next](06-materialized-views.md)
