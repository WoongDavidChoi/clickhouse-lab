# 2. Tables and Data

Create tables, then insert and query data with SQL.

## At a glance

```text
hs.orders                               hs.countries
order_id, order_time, customer,         code, name
country ───────────── JOIN ───────────▶ code
amount, tags[], coupon
```

| Different from most databases | Step |
|---|---|
| You choose an `ENGINE` and an `ORDER BY` | 2-1 |
| A column can hold an array | 2-4 |
| The primary key does not prevent duplicates | 2-6 |

## 2-1. Create a table

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.orders
(
    order_id   UInt64,
    order_time DateTime('UTC'),
    customer   String,
    country    LowCardinality(String),
    amount     Decimal(10, 2),
    tags       Array(String),
    coupon     Nullable(String)
)
ENGINE = MergeTree
ORDER BY (country, order_time);
DESCRIBE TABLE hs.orders SETTINGS describe_compact_output = 1;
SQL
```

**Output**

```text
   ┌─name───────┬─type───────────────────┐
1. │ order_id   │ UInt64                 │
2. │ order_time │ DateTime('UTC')        │
3. │ customer   │ String                 │
4. │ country    │ LowCardinality(String) │
5. │ amount     │ Decimal(10, 2)         │
6. │ tags       │ Array(String)          │
7. │ coupon     │ Nullable(String)       │
   └────────────┴────────────────────────┘
```

**Explanation**

- `ENGINE = MergeTree`: the standard storage engine.
- `ORDER BY (country, order_time)`: data is stored on disk in this order. Choose it to match your most common filters.
- `LowCardinality(String)`: suits strings with few distinct values, such as country codes.
- `Nullable`: use it only where you need it. It costs extra because NULL flags are stored separately.

## 2-2. Insert and read data

**Input**

```bash
ch <<'SQL'
INSERT INTO hs.orders VALUES
 (1,'2026-12-01 09:00:00','kim','KR',12.50,['book'],NULL),
 (2,'2026-12-01 10:30:00','lee','KR',99.90,['pc','sale'],'WELCOME'),
 (3,'2026-12-02 11:00:00','smith','US',45.00,['book','gift'],NULL),
 (4,'2026-12-02 12:15:00','tanaka','JP',30.00,[],NULL),
 (5,'2026-12-03 08:20:00','park','KR',7.25,['food'],'WELCOME');
SELECT * FROM hs.orders ORDER BY order_id;
SQL
```

**Output**

```text
   ┌─order_id─┬──────────order_time─┬─customer─┬─country─┬─amount─┬─tags────────────┬─coupon──┐
1. │        1 │ 2026-12-01 09:00:00 │ kim      │ KR      │   12.5 │ ['book']        │ ᴺᵁᴸᴸ    │
2. │        2 │ 2026-12-01 10:30:00 │ lee      │ KR      │   99.9 │ ['pc','sale']   │ WELCOME │
3. │        3 │ 2026-12-02 11:00:00 │ smith    │ US      │     45 │ ['book','gift'] │ ᴺᵁᴸᴸ    │
4. │        4 │ 2026-12-02 12:15:00 │ tanaka   │ JP      │     30 │ []              │ ᴺᵁᴸᴸ    │
5. │        5 │ 2026-12-03 08:20:00 │ park     │ KR      │   7.25 │ ['food']        │ WELCOME │
   └──────────┴─────────────────────┴──────────┴─────────┴────────┴─────────────────┴─────────┘
```

**Explanation**

Five rows were stored. `tags` holds arrays directly. An empty array `[]` and NULL are different values.

## 2-3. Aggregate data

**Input**

```bash
ch -q "SELECT country, count() AS orders, sum(amount) AS total, round(avg(amount), 2) AS avg, countIf(coupon IS NOT NULL) AS with_coupon FROM hs.orders GROUP BY country ORDER BY total DESC"
```

**Output**

```text
   ┌─country─┬─orders─┬──total─┬───avg─┬─with_coupon─┐
1. │ KR      │      3 │ 119.65 │ 39.88 │           2 │
2. │ US      │      1 │     45 │    45 │           0 │
3. │ JP      │      1 │     30 │    30 │           0 │
   └─────────┴────────┴────────┴───────┴─────────────┘
```

**Explanation**

`countIf(condition)` counts only the rows that match. It is shorter than `count(CASE WHEN ...)`.

## 2-4. Expand arrays into rows

**Input**

```bash
ch -q "SELECT tag, count() AS cnt, groupArray(customer) AS customers FROM hs.orders ARRAY JOIN tags AS tag GROUP BY tag ORDER BY cnt DESC, tag"
```

**Output**

```text
   ┌─tag──┬─cnt─┬─customers───────┐
1. │ book │   2 │ ['kim','smith'] │
2. │ food │   1 │ ['park']        │
3. │ gift │   1 │ ['smith']       │
4. │ pc   │   1 │ ['lee']         │
5. │ sale │   1 │ ['lee']         │
   └──────┴─────┴─────────────────┘
```

**Explanation**

`ARRAY JOIN` makes one row per array element. Tanaka's order has an empty `tags` array, so it does not appear. Use `LEFT ARRAY JOIN` to keep such rows.

## 2-5. Join two tables

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.countries (code LowCardinality(String), name String) ENGINE = MergeTree ORDER BY code;
INSERT INTO hs.countries VALUES ('KR','Korea'),('US','United States'),('JP','Japan');
SELECT c.name, sum(o.amount) AS total FROM hs.orders AS o JOIN hs.countries AS c ON o.country = c.code GROUP BY c.name ORDER BY total DESC;
SQL
```

**Output**

```text
   ┌─name──────────┬──total─┐
1. │ Korea         │ 119.65 │
2. │ United States │     45 │
3. │ Japan         │     30 │
   └───────────────┴────────┘
```

**Explanation**

This works like a join in any SQL database. Joining two large tables can use a lot of memory, so the smaller table usually goes on the right.

## 2-6. Check that the primary key allows duplicates

**Input**

```bash
ch <<'SQL'
CREATE TABLE hs.pk_test (id UInt32, v String) ENGINE = MergeTree PRIMARY KEY id ORDER BY id;
INSERT INTO hs.pk_test VALUES (1,'first');
INSERT INTO hs.pk_test VALUES (1,'second');
SELECT * FROM hs.pk_test ORDER BY v;
SQL
```

**Output**

```text
   ┌─id─┬─v──────┐
1. │  1 │ first  │
2. │  1 │ second │
   └────┴────────┘
```

**Explanation**

Two rows with `id = 1` were stored. **In ClickHouse, the primary key is for finding data quickly. It does not enforce uniqueness.** This is the biggest difference from PostgreSQL and MySQL.

## 2-7. Insert the wrong type (expected error)

**Input**

```bash
ch -q "INSERT INTO hs.pk_test SELECT 'abc', 'x'" 2>&1 | cut -c1-200 | head -3
```

**Output**

```text
Received exception from server (version 26.11.24):
Code: 6. DB::Exception: Received from localhost:9000. DB::Exception: Cannot parse string 'abc' as UInt32: syntax error at begin of string. Note: there are toUInt32OrZero and toUInt32OrNull functions, 
(query: INSERT INTO hs.pk_test SELECT 'abc', 'x')
```

**Explanation**

This error is intentional. `'abc'` cannot become a number, so the INSERT was rejected. The message also names functions that return 0 or NULL when a conversion fails.

---

[Previous](01-architecture.md) | [Index](README.md) | [Next](03-storage.md)
