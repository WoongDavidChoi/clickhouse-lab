# 6. Materialized Views

Aggregate data automatically as it arrives.

## At a glance

```text
INSERT ─▶ hs.clicks (source) ── hs.clicks_mv ──▶ hs.clicks_hourly (hourly totals)
                                aggregates only the new rows
```

| Type | When it runs | Steps |
|---|---|---|
| Regular (incremental) MV | On every INSERT into the source | 6-1 to 6-4 |
| Refreshable MV | On a schedule, recalculating everything | 6-5 |

## 6-1. Create the source, target, and view

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.clicks (ts DateTime('UTC'), page String, user_id UInt32) ENGINE = MergeTree ORDER BY ts;
CREATE TABLE hs.clicks_hourly (hour DateTime('UTC'), page String, clicks SimpleAggregateFunction(sum, UInt64), users AggregateFunction(uniq, UInt32))
ENGINE = AggregatingMergeTree ORDER BY (hour, page);
INSERT INTO hs.clicks VALUES ('2026-12-01 08:00:00', '/before-mv', 1);
CREATE MATERIALIZED VIEW hs.clicks_mv TO hs.clicks_hourly AS
SELECT toStartOfHour(ts) AS hour, page, count() AS clicks, uniqState(user_id) AS users FROM hs.clicks GROUP BY hour, page;
SHOW TABLES FROM hs LIKE 'clicks%';
SQL
```

**Output**

```text
   ┌─name──────────┐
1. │ clicks        │
2. │ clicks_hourly │
3. │ clicks_mv     │
   └───────────────┘
```

**Explanation**

The view itself is only a rule. Results are stored in `hs.clicks_hourly`, the table named after `TO`. One `/before-mv` row was inserted before the view was created, for comparison in the next step.

## 6-2. Check that inserts are aggregated automatically

**Input**

```bash
ch <<'SQL'
INSERT INTO hs.clicks SELECT toDateTime('2026-12-01 09:00:00','UTC') + number % 7200, ['/home','/cart'][1 + number % 2], number % 100 FROM numbers(100000);
INSERT INTO hs.clicks SELECT toDateTime('2026-12-01 09:00:00','UTC') + number % 3600, '/home', 1000 + number % 50 FROM numbers(10000);
SELECT hour, page, sum(clicks) AS clicks, uniqMerge(users) AS users FROM hs.clicks_hourly GROUP BY hour, page ORDER BY hour, page;
SQL
```

**Output**

```text
   ┌────────────────hour─┬─page──┬─clicks─┬─users─┐
1. │ 2026-12-01 09:00:00 │ /cart │  25200 │    50 │
2. │ 2026-12-01 09:00:00 │ /home │  35200 │   100 │
3. │ 2026-12-01 10:00:00 │ /cart │  24800 │    50 │
4. │ 2026-12-01 10:00:00 │ /home │  24800 │    50 │
   └─────────────────────┴───────┴────────┴───────┘
```

**Explanation**

Data was inserted only into the source, but the target table filled up too.

- The two INSERTs were combined: `/home` at 09:00 has 25,200 + 10,000 = 35,200 clicks.
- **`/before-mv` is missing.** A materialized view does not process data that existed before it.

## 6-3. Load the earlier data (backfill)

**Input**

```bash
ch <<'SQL'
INSERT INTO hs.clicks_hourly SELECT toStartOfHour(ts) AS hour, page, count(), uniqState(user_id) FROM hs.clicks WHERE ts < '2026-12-01 09:00:00' GROUP BY hour, page;
SELECT (SELECT count() FROM hs.clicks) AS source_rows, (SELECT sum(clicks) FROM hs.clicks_hourly) AS mv_clicks;
SQL
```

**Output**

```text
   ┌─source_rows─┬─mv_clicks─┐
1. │      110001 │    110001 │
   └─────────────┴───────────┘
```

**Explanation**

After the earlier data was loaded by hand, the source and the totals both show 110,001. The `WHERE` condition must not overlap with data the view has already processed, or it will be counted twice.

## 6-4. Check that totals survive when the source is emptied

**Input**

```bash
ch <<'SQL'
TRUNCATE TABLE hs.clicks;
SELECT (SELECT count() FROM hs.clicks) AS source_rows, (SELECT sum(clicks) FROM hs.clicks_hourly) AS mv_clicks;
SQL
```

**Output**

```text
   ┌─source_rows─┬─mv_clicks─┐
1. │           0 │    110001 │
   └─────────────┴───────────┘
```

**Explanation**

The totals stay after the source is emptied. A materialized view reacts only to INSERTs. It does not follow deletes or updates in the source.

This lets you keep raw data briefly and totals for a long time. If you correct the source data, though, you must correct the totals yourself.

## 6-5. Create a view that refreshes on a schedule

**Input**

```bash
ch <<'SQL'
CREATE MATERIALIZED VIEW hs.top_country REFRESH EVERY 1 HOUR ENGINE = MergeTree ORDER BY country AS
SELECT country, sum(revenue) AS revenue, now() AS refreshed_at FROM hs.events GROUP BY country;
SYSTEM WAIT VIEW hs.top_country;
SELECT * FROM hs.top_country ORDER BY revenue DESC LIMIT 3;
SELECT view, status, last_success_time, next_refresh_time, exception FROM system.view_refreshes WHERE database='hs';
SQL
```

**Output**

```text
   ┌─country─┬──────revenue─┬────────refreshed_at─┐
1. │ US      │ 157126965.37 │ 2026-12-18 19:35:03 │
2. │ GB      │ 157054325.84 │ 2026-12-18 19:35:03 │
3. │ JP      │ 156822048.12 │ 2026-12-18 19:35:03 │
   └─────────┴──────────────┴─────────────────────┘
   ┌─view────────┬─status────┬───last_success_time─┬───next_refresh_time─┬─exception─┐
1. │ top_country │ Scheduled │ 2026-12-18 19:35:03 │ 2026-12-18 20:00:00 │           │
   └─────────────┴───────────┴─────────────────────┴─────────────────────┴───────────┘
```

**Explanation**

This view reruns the full query every hour and replaces the result. The next refresh is at 20:00, and `exception` is empty. It suits complex joins and cases where slightly old data is acceptable.

---

[Previous](05-engines.md) | [Index](README.md) | [Next](07-mutations-ttl.md)
