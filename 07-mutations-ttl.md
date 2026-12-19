# 7. Changing Data and TTL

Update and delete data, and expire old data automatically.

## At a glance

| Method | What it does | Notes |
|---|---|---|
| `ALTER TABLE ... UPDATE` | Rewrites the affected parts | Expensive. For occasional bulk changes |
| `DELETE FROM` | Only marks rows as deleted | Fast. Rows are really removed during a merge |
| `UPDATE ... SET` | Saves only the changed values in a patch part | Fast for a small number of rows |
| TTL | Deletes rows past a set age | Automatic |

Parts never change after they are written. Updates and deletes therefore write new parts or add markers.

## 7-1. Update with ALTER (mutation)

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.mut (id UInt32, status String, v UInt32) ENGINE = MergeTree ORDER BY id
SETTINGS enable_block_number_column = 1, enable_block_offset_column = 1;
INSERT INTO hs.mut SELECT number, 'new', number FROM numbers(1000000);
ALTER TABLE hs.mut UPDATE status = 'old' WHERE id < 500000 SETTINGS mutations_sync = 1;
SELECT status, count() FROM hs.mut GROUP BY status ORDER BY status;
SELECT mutation_id, command, is_done, parts_to_do FROM system.mutations WHERE database='hs' AND table='mut';
SQL
```

**Output**

```text
   ┌─status─┬─count()─┐
1. │ new    │  500000 │
2. │ old    │  500000 │
   └────────┴─────────┘
   ┌─mutation_id────┬─command───────────────────────────────────┬─is_done─┬─parts_to_do─┐
1. │ mutation_2.txt │ (UPDATE status = 'old' WHERE id < 500000) │       1 │           0 │
   └────────────────┴───────────────────────────────────────────┴─────────┴─────────────┘
```

**Explanation**

The status of 500,000 rows changed to `old`. `ALTER ... UPDATE` normally runs in the background, but `mutations_sync = 1` waits for it to finish. Check progress with `is_done` in `system.mutations`.

The two table `SETTINGS` are needed for the lightweight UPDATE in 7-3.

## 7-2. Lightweight DELETE

**Input**

```bash
ch <<'SQL'
DELETE FROM hs.mut WHERE id < 100000;
SELECT count() AS visible_rows FROM hs.mut;
SELECT name, rows, has_lightweight_delete FROM system.parts WHERE database='hs' AND table='mut' AND active;
SQL
```

**Output**

```text
   ┌─visible_rows─┐
1. │       900000 │
   └──────────────┘
   ┌─name────────┬────rows─┬─has_lightweight_delete─┐
1. │ all_1_1_0_3 │ 1000000 │                      1 │
   └─────────────┴─────────┴────────────────────────┘
```

**Explanation**

Queries see 900,000 rows, but the part still holds 1,000,000, because the rows were only marked as deleted. **Disk space is freed only after a merge.** Keep this in mind for data that must be erased immediately, such as personal data.

## 7-3. Lightweight UPDATE

**Input**

```bash
ch <<'SQL'
UPDATE hs.mut SET status = 'patched' WHERE id BETWEEN 200000 AND 200009;
SELECT status, count() FROM hs.mut GROUP BY status ORDER BY status;
SELECT name, rows FROM system.parts WHERE database='hs' AND table='mut' AND active ORDER BY name;
SQL
```

**Output**

```text
   ┌─status──┬─count()─┐
1. │ new     │  500000 │
2. │ old     │  399990 │
3. │ patched │      10 │
   └─────────┴─────────┘
   ┌─name───────────────────────────────────────────────┬────rows─┐
1. │ all_1_1_0_3                                        │ 1000000 │
2. │ patch-9f19236ae0562907d42d19838c3142fd-all_5_5_0_4 │      10 │
   └────────────────────────────────────────────────────┴─────────┘
```

**Explanation**

The original part (`all_1_1_0_3`) is unchanged, and a 10-row `patch-...` part was added. ClickHouse applies the patch when you query, so you see the new values.

> **Warning:** this patch was missing from the backup. See 9-9 and 9-12.

## 7-4. Try to update a sorting key column (expected error)

**Input**

```bash
ch -q "ALTER TABLE hs.mut UPDATE id = id + 1 WHERE 1" 2>&1 | cut -c1-200 | head -3
```

**Output**

```text
Received exception from server (version 26.11.24):
Code: 420. DB::Exception: Received from localhost:9000. DB::Exception: Cannot UPDATE key column `id`. (CANNOT_UPDATE_COLUMN)
(query: ALTER TABLE hs.mut UPDATE id = id + 1 WHERE 1)
```

**Explanation**

This error is intentional. Changing the sorting key would change where the row is stored, so it is not allowed. If you must change it, delete the row and insert it again.

## 7-5. Delete old rows automatically with TTL

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.logs (ts DateTime, msg String) ENGINE = MergeTree ORDER BY ts;
INSERT INTO hs.logs VALUES (now() - INTERVAL 40 DAY, 'old'), (now() - INTERVAL 1 DAY, 'recent');
SELECT 'before TTL' AS step, msg FROM hs.logs ORDER BY ts;
ALTER TABLE hs.logs MODIFY TTL ts + INTERVAL 30 DAY SETTINGS mutations_sync = 1;
OPTIMIZE TABLE hs.logs FINAL;
SELECT 'after TTL' AS step, msg FROM hs.logs ORDER BY ts;
SQL
```

**Output**

```text
   ┌─step───────┬─msg────┐
1. │ before TTL │ old    │
2. │ before TTL │ recent │
   └────────────┴────────┘
   ┌─step──────┬─msg────┐
1. │ after TTL │ recent │
   └───────────┴────────┘
```

**Explanation**

The `old` row, past the 30-day limit, was deleted. TTL is normally applied during merges, so rows do not disappear the moment they expire. `OPTIMIZE ... FINAL` was used here to show the result right away.

## 7-6. Add and drop a column

**Input**

```bash
ch <<'SQL'
ALTER TABLE hs.logs ADD COLUMN level LowCardinality(String) DEFAULT 'info' AFTER ts;
SELECT * EXCEPT ts FROM hs.logs;
ALTER TABLE hs.logs DROP COLUMN level;
DESCRIBE TABLE hs.logs SETTINGS describe_compact_output = 1;
SQL
```

**Output**

```text
   ┌─level─┬─msg────┐
1. │ info  │ recent │
   └───────┴────────┘
   ┌─name─┬─type─────┐
1. │ ts   │ DateTime │
2. │ msg  │ String   │
   └──────┴──────────┘
```

**Explanation**

Adding a column does not rewrite existing data. Existing rows get the default value `info` when they are read. `* EXCEPT ts` selects every column except `ts`.

---

[Previous](06-materialized-views.md) | [Index](README.md) | [Next](08-integration.md)
