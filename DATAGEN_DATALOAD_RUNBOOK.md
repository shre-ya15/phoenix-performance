# Phoenix performance: TPC-DS data generation and load (go-to runbook)

This document is the end-to-end procedure for **`phoenix-performance`**: build the TPC-DS generator, write **`store_sales`** to HDFS, bulk load **`store_sales`** and **`date_dim`** into Phoenix, then add indexes and views. It matches the CDH 7 + JDK 17 + Kerberos style setup we used; replace hostnames, principals, and paths with yours.

---

## 1. What you get at the end

| Artifact | Description |
|----------|-------------|
| HDFS | `${PHOENIX_PERF_HDFS_BASE}/${SCALE}/store_sales/...` — delimited TPC-DS `store_sales` |
| HDFS | `${PHOENIX_PERF_HDFS_BASE}/date_dim.txt` — copy of bundled `data/date_dim.txt` (staged for bulk load) |
| Phoenix | Tables from `ddl/CreateTables.sql` (including **`store_sales`**, **`date_dim`**) |
| Phoenix | Optional secondary indexes: **`STORE_INDEX`**, **`CUSTOMER_INDEX`** (`ddl/Secondary*.sql`, **`ASYNC`**) |
| Phoenix | Optional views: **`v_store_sales_with_store`**, **`v_date_dim_current_year`** (`ddl/CreateViews.sql`) |

**Scope:** This repo’s `load_data.sh` loads **`store_sales`** from generated data and **`date_dim`** from **`data/date_dim.txt`**. It does **not** bulk load every TPC-DS dimension/fact table unless you extend the scripts.

---

## 2. Paths and conventions

| Symbol | Meaning | Example |
|--------|---------|---------|
| **`REPO`** | Clone or tarball root of `phoenix-performance` on the gateway | `/root/phoenix-performance` |
| **`SCALE`** | TPC-DS scale factor (integer) | `4` |
| **`PHOENIX_PERF_HDFS_BASE`** | Durable HDFS prefix (not `/tmp`) | `/user/hbase/phoenix-tpcds` |
| **`ZK`** | Phoenix / HBase ZooKeeper connect string | `vc0405.halxg.cloudera.com:2181:/hbase` |

All shell snippets below assume you set these (or use the literal values you already use).

**Working directory rule:** Run **`generate_data.sh`** and **`load_data.sh`** from **`REPO`** (the directory that contains those files and the `ddl/`, `data/`, `tpcds-gen/` folders).

---

## 3. Prerequisites (gateway host)

Install or verify on the machine where you run the scripts (e.g. `vc0401`):

- **Java** (JDK 8+; CDH 7 often uses JDK 17 for clients)
- **Apache Hadoop client**: `hadoop`, `hdfs` on `PATH`; `/etc/hadoop/conf` present
- **HBase shell**: `hbase` on `PATH` (optional but used by `load_data.sh`)
- **Build tools:** `gcc`, `make`, `javac`, **`mvn`** (Maven), **`patch`**, **`unzip`**
- **Phoenix:** parcel or install with **`sqlline.py`**, **`psql.py`**, **`phoenix-client.jar`**
- **Kerberos (if enabled):** `kinit` and a principal that can run YARN jobs and write your HDFS base path

---

## 4. Get the code onto the cluster

### Option A — Git

```sh
export REPO=/root/phoenix-performance
mkdir -p "$(dirname "$REPO")"
git clone <your-fork-url> "$REPO"
cd "$REPO"
git checkout <branch>   # if you use a feature branch
```

### Option B — Tarball from your laptop

On the **laptop** (after you build a release archive if that is your process):

```sh
scp -i ~/Keys/systest.pem ./phoenix-performance-cluster.tar.gz systest@vc0401.halxg.cloudera.com:/tmp/
```

On **vc0401**:

```sh
export REPO=/root/phoenix-performance
mkdir -p "$REPO"
tar -xzf /tmp/phoenix-performance-cluster.tar.gz -C "$REPO" --strip-components=1   # adjust if your tarball layout differs
cd "$REPO"
```

---

## 5. One-time: HDFS home for your runtime user

If the user that runs MapReduce (e.g. **`hbase`**) cannot create **`/user/<username>`**, create it as **`hdfs`** (with a valid ticket) and fix ownership.

Example (names vary by site):

```sh
# As hdfs (after kinit as hdfs if required):
hdfs dfs -mkdir -p /user/hbase
hdfs dfs -chown hbase:hbase /user/hbase
```

Use an **`PHOENIX_PERF_HDFS_BASE`** under that home, e.g. **`/user/hbase/phoenix-tpcds`**.

---

## 6. `cluster-env.sh` (required on CDH)

`generate_data.sh` and `load_data.sh` automatically **`source`** **`$REPO/cluster-env.sh`** if it exists.  
**`cluster-env.sh` is gitignored** — create it from the example:

```sh
cd "$REPO"
cp cluster-env.sh.example cluster-env.sh
chmod 600 cluster-env.sh
```

Edit **`cluster-env.sh`** and set at least the following (adjust paths and hostnames).

### 6.1 Minimal CDH example (copy and edit)

```sh
# --- HDFS workspace (durable; not /tmp) ---
export PHOENIX_PERF_HDFS_BASE=/user/hbase/phoenix-tpcds

# --- Phoenix clients (CDH parcel symlinks) ---
export PHOENIX_PSQL=/opt/cloudera/parcels/CDH/lib/phoenix/bin/sqlline.py
# load_data.sh uses psql.py next to this bin for -t TABLE ... when present:
# /opt/cloudera/parcels/CDH/lib/phoenix/bin/psql.py
export PHOENIX_CLIENT_JAR=/opt/cloudera/parcels/CDH/lib/phoenix/phoenix-client.jar

# --- Optional: explicit ZK for interactive sqlline (not read by scripts; for your shell) ---
export ZK=vc0405.halxg.cloudera.com:2181:/hbase

# --- Optional: skip HBase presplit if split/balance errors on HBase 2.x ---
# export PHOENIX_PERF_SKIP_PRESPLIT=1

# --- Optional later: JMeter / runner ---
# export PHOENIX_PERF_DEPLOY_BASE=/root/phoenix-performance
# export PHOENIX_PERF_JMETER_JMX=/root/phoenix-performance/temp.jmx
```

**Notes:**

- **`PHOENIX_BULKLOAD_LIBJARS`** and protobuf / **`HADOOP_CLASSPATH`** pieces are **auto-detected** on CDH by `load_data.sh` when parcel jars exist. Override only if auto-detection fails (see **Section 12**).
- **`load_data.sh`** sets **`HADOOP_CLIENT_OPTS`** with **`--add-opens java.base/java.nio=ALL-UNNAMED`** by default for JDK 16+ unless you set **`PHOENIX_BULKLOAD_JAVA_OPTS`** (empty disables).

### 6.2 Load `cluster-env.sh` in your shell

Whenever you open a new session:

```sh
export REPO=/root/phoenix-performance
set -a
. "$REPO/cluster-env.sh"
set +a
```

(`set -a` exports every variable assigned while sourcing.)

---

## 7. Kerberos

If the cluster uses Kerberos:

```sh
kinit -kt /path/to/keytab your_principal
# or: kinit your_principal
```

Use a principal that:

- Is **not banned** by YARN (many sites ban **`hdfs`** for submissions)
- Can **write** `${PHOENIX_PERF_HDFS_BASE}` on HDFS

---

## 8. Data generation (`generate_data.sh`)

### 8.1 When to run

- First time, or when you want a new scale factor / regenerated `store_sales` under a new `${SCALE}`.

### 8.2 Command

From **`REPO`**:

```sh
cd "$REPO"
set -a; . "$REPO/cluster-env.sh"; set +a

export SCALE=4    # example; must match load step later

./generate_data.sh "$SCALE" "$PHOENIX_PERF_HDFS_BASE"
```

Equivalent if you omit the second argument (uses `PHOENIX_PERF_HDFS_BASE` from `cluster-env.sh`):

```sh
./generate_data.sh "$SCALE"
```

### 8.3 What it does (short)

- Builds native **`dsdgen`** under **`tpcds-gen/`** (`make` → **`build_dsdgen.sh`**)
- Runs **`mvn package`** in **`tpcds-gen/`** to produce **`tpcds-gen/target/tpcds-gen-*.jar`**
- Runs a **MapReduce** job from **`tpcds-gen/`** to write:
  - **`${PHOENIX_PERF_HDFS_BASE}/${SCALE}/store_sales/`** (under that, the **`store_sales`** output directory the bulk loader expects)

### 8.4 Verify HDFS output

```sh
hdfs dfs -ls "$PHOENIX_PERF_HDFS_BASE/$SCALE/store_sales/store_sales"
```

You should see part file(s) (e.g. `data-m-...`). A **`_SUCCESS`** marker may or may not appear depending on the job; missing **`_SUCCESS`** with a large part file can still be OK if the job completed—confirm with size/YARN.

---

## 9. Data load (`load_data.sh`)

### 9.1 When to run

- After **`generate_data.sh`** succeeded for the same **`SCALE`** and **`PHOENIX_PERF_HDFS_BASE`**.

### 9.2 Command

From **`REPO`**:

```sh
cd "$REPO"
set -a; . "$REPO/cluster-env.sh"; set +a

export SCALE=4
export ZK=vc0405.halxg.cloudera.com:2181:/hbase   # your quorum:2181:/znode

./load_data.sh "$SCALE" "$ZK" "$PHOENIX_PERF_HDFS_BASE"
```

If the third argument is omitted, **`PHOENIX_PERF_HDFS_BASE`** from `cluster-env.sh` is used:

```sh
./load_data.sh "$SCALE" "$ZK"
```

### 9.3 What it does (order)

1. **`${PSQL} ${ZK} ddl/CreateTables.sql`** — Phoenix DDL
2. **`ddl/disableKeepDeleted`** piped to **`hbase shell`**
3. **`psql.py -t STORE_SALES ... ddl/50kRecords.csv`** — seed rows for split workflow
4. **`ddl/presplit`** → **`hbase shell`** (unless **`PHOENIX_PERF_SKIP_PRESPLIT=1`**)
5. **`psql.py -t STORE_SALES ... ddl/DeleteFromStoreSales.sql`**
6. **`ddl/majorCompactStoreSales`** → **`hbase shell`**
7. **`hadoop jar phoenix-client.jar CsvBulkLoadTool`** for **`STORE_SALES`** from  
   **`${PHOENIX_PERF_HDFS_BASE}/${SCALE}/store_sales/store_sales`**
8. **`hdfs dfs -put`** **`data/date_dim.txt`** → **`${PHOENIX_PERF_HDFS_BASE}/date_dim.txt`**
9. **`CsvBulkLoadTool`** for **`DATE_DIM`** from that file

### 9.4 Verify in Phoenix

```sh
export PSQL=/opt/cloudera/parcels/CDH/lib/phoenix/bin/sqlline.py
"$PSQL" "$ZK"
```

```sql
SELECT COUNT(*) FROM store_sales;
SELECT COUNT(*) FROM date_dim;
```

Expect **`date_dim`** row count **73049** for the bundled TPC-DS `date_dim` file.

---

## 10. Secondary indexes (large tables — use `ASYNC`)

From **`REPO`**, after a successful load:

```sh
export REPO=/root/phoenix-performance
export ZK=vc0405.halxg.cloudera.com:2181:/hbase
export PSQL=/opt/cloudera/parcels/CDH/lib/phoenix/bin/sqlline.py

"$PSQL" "$ZK" "$REPO/ddl/SecondaryStore.sql"
"$PSQL" "$ZK" "$REPO/ddl/SecondaryCustomer.sql"
```

**If you see `ERROR 1013` / table already exists** for a half-created index, drop then recreate:

```sh
"$PSQL" "$ZK" "$REPO/ddl/DropSecondaryIndexes.sql"
```

If the second `DROP` errors because **`customer_index`** never existed, that is fine; or run drops one at a time in sqlline.

**Monitor indexes:**

```text
!indexes STORE_SALES
```

**Do not** rely on `SELECT ... INDEX_NAME FROM SYSTEM.CATALOG` — column names differ by Phoenix version.

---

## 11. Views

```sh
"$PSQL" "$ZK" "$REPO/ddl/CreateViews.sql"
```

Optional checks:

```sql
SELECT COUNT(*) FROM v_store_sales_with_store;
SELECT COUNT(*) FROM v_date_dim_current_year;
```

---

## 12. Troubleshooting reference

| Symptom | What to do |
|---------|------------|
| **`mkdir: Permission denied`** under `/user` | Create **`/user/<runtime_user>`** and **`chown`** as **`hdfs`** (with ticket). |
| **`Requested user hdfs is banned`** (YARN) | **`kinit`** as **`hbase`** (or another allowed user); use HDFS paths that user can write. |
| **`sqlline.py: unrecognized arguments: -t`** | Set **`PHOENIX_PSQL`** to **`sqlline.py`**; ensure **`psql.py`** exists beside it for **`load_data.sh`** table ops. |
| **`NoClassDefFoundError` / `ProtocolMessageEnum`** on bulk load | `load_data.sh` auto-adds **`hbase-shaded-protobuf`** / scanned jar to classpath. If it fails, set **`PHOENIX_BULKLOAD_EXTRA_CLASSPATH`** to the jar found by: `P=$(ls -1d /opt/cloudera/parcels/CDH-* \| head -1); for j in "$P"/lib/hbase/lib/*.jar; do jar tf "$j" 2>/dev/null \| grep -q ProtocolMessageEnum && echo "$j"; done` |
| **`InaccessibleObjectException` `java.nio.Bits`** | `load_data.sh` adds **`--add-opens java.base/java.nio`** via **`HADOOP_CLIENT_OPTS`** by default. |
| **Presplit / `Region not splittable`** | **`export PHOENIX_PERF_SKIP_PRESPLIT=1`** in **`cluster-env.sh`**, rerun load (or only fix presplit manually). |
| **Sync `CREATE INDEX` scan timeouts (60s)** | DDL uses **`ASYNC`**; do not switch back to sync for this table size without raising client timeouts. |
| **`/bin/sh: which: syntax error`** when starting **`sqlline`** | Broken shell export of **`which`**. Run: `env -i HOME="$HOME" PATH="/usr/bin:/bin:$PATH" USER="$USER" "$PSQL" "$ZK"` |
| **Stale index metadata (`STORE_INDEX` exists)** | **`ddl/DropSecondaryIndexes.sql`** or **`DROP INDEX ... ON store_sales`** then rerun **`Secondary*.sql`**. |

---

## 13. Quick command checklist (copy flow)

```sh
# 0) Session
export REPO=/root/phoenix-performance
export SCALE=4
export ZK=vc0405.halxg.cloudera.com:2181:/hbase
export PSQL=/opt/cloudera/parcels/CDH/lib/phoenix/bin/sqlline.py
set -a; . "$REPO/cluster-env.sh"; set +a
kinit ...   # if Kerberos

# 1) Generate TPC-DS store_sales on HDFS
cd "$REPO"
./generate_data.sh "$SCALE"

# 2) Load Phoenix + bulk load
./load_data.sh "$SCALE" "$ZK"

# 3) Indexes + views
"$PSQL" "$ZK" "$REPO/ddl/SecondaryStore.sql"
"$PSQL" "$ZK" "$REPO/ddl/SecondaryCustomer.sql"
"$PSQL" "$ZK" "$REPO/ddl/CreateViews.sql"

# 4) Verify
"$PSQL" "$ZK"
-- !indexes STORE_SALES
-- SELECT COUNT(*) FROM store_sales;
-- SELECT COUNT(*) FROM date_dim;
```

---

## 14. Files reference (what runs what)

| File | Run by | Purpose |
|------|--------|---------|
| **`cluster-env.sh`** | You (source); scripts auto-source | Exports **`PHOENIX_PERF_HDFS_BASE`**, Phoenix paths, optional flags |
| **`generate_data.sh`** | You, from **`REPO`** | Build generator + MR **`store_sales`** → HDFS |
| **`load_data.sh`** | You, from **`REPO`** | DDL, seed/split/delete, **`CsvBulkLoadTool`**, **`date_dim`** |
| **`ddl/CreateTables.sql`** | `load_data.sh` | Base Phoenix tables |
| **`ddl/50kRecords.csv`** | `load_data.sh` (via **`psql.py -t`**) | Seed for presplit workflow |
| **`ddl/DeleteFromStoreSales.sql`** | `load_data.sh` | Remove seed before bulk load |
| **`ddl/disableKeepDeleted`**, **`ddl/presplit`**, **`ddl/majorCompactStoreSales`** | `load_data.sh` → **`hbase shell`** | HBase maintenance around split/load |
| **`ddl/SecondaryStore.sql`**, **`ddl/SecondaryCustomer.sql`** | You via **`sqlline`** | **`CREATE INDEX ... ASYNC`** |
| **`ddl/DropSecondaryIndexes.sql`** | You (only if needed) | Drop stuck secondary indexes |
| **`ddl/CreateViews.sql`** | You via **`sqlline`** | Views |
| **`data/date_dim.txt`** | `load_data.sh` | Bundled **`date_dim`** data |
| **`ddl/CheckAsyncIndexes.sql`** | You (optional) | Catalog probe + comments |
| **`tpcds-gen/`** | **`generate_data.sh`** | TPC-DS generator build + MR jar |

---

## 15. After data is ready

- **`README.md`** in this repo describes JMeter / **`setup_testenv.sh`** / **`runner/runTest.py`** for performance tests (separate from this runbook).
- Set **`PHOENIX_PERF_DEPLOY_BASE`** and **`PHOENIX_PERF_JMETER_JMX`** in **`cluster-env.sh`** when you wire that phase.

---

*Runbook version: aligned with `phoenix-performance` scripts that source **`cluster-env.sh`**, CDH parcel paths, JDK 17 bulk-load client opts, and **`ASYNC`** secondary indexes.*
