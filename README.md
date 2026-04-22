**Full step-by-step (commands, exports, paths, troubleshooting):** see **[`DATAGEN_DATALOAD_RUNBOOK.md`](DATAGEN_DATALOAD_RUNBOOK.md)**.

Sample instructions:

	# Copy cluster-env.sh.example → cluster-env.sh and set PHOENIX_PERF_HDFS_BASE (durable HDFS prefix),
	# PHOENIX_PSQL, PHOENIX_CLIENT_JAR, and on CDH PHOENIX_BULKLOAD_LIBJARS / PHOENIX_BULKLOAD_HADOOP_CLASSPATH.
	#
	# Build data into HDFS (second arg or PHOENIX_PERF_HDFS_BASE).
	./generate_data.sh 2 /user/$(whoami)/phoenix-tpcds && \
		./load_data.sh 2 zk-host:2181:/hbase /user/$(whoami)/phoenix-tpcds

	# Optional: secondary indexes + simple views (Phoenix single-table views only).
	# $PHOENIX_PSQL $ZK ddl/SecondaryStore.sql
	# $PHOENIX_PSQL $ZK ddl/SecondaryCustomer.sql
	# $PHOENIX_PSQL $ZK ddl/CreateViews.sql

	# Edit clienthosts to specify the hosts that will run JMeter.
	# Assumes passwordless SSH access.

	# Setup the test environment (JMeter install path: PHOENIX_PERF_DEPLOY_BASE, default /root/phoenix-performance).
	./build_driver.sh && \
		./setup_testenv.sh

	# Export PHOENIX_PERF_DEPLOY_BASE / PHOENIX_PERF_JMETER_JMX when running runner/ if non-default.

	# Install numpy and scipy
	yum install -y numpy scipy

	# Switch into the directory for running tests
	cd runner
	# Run various styles of queries providing the JMX "scenario"
	./RunPointStyle.sh jmeter_tests/Point_NoJoin_NoGroup_Pri1.jmx

## Fork changes (cluster / durable paths)

- **`cluster-env.sh.example`**: documented env vars; copy to **`cluster-env.sh`** (gitignored) on the gateway.
- **`generate_data.sh` / `load_data.sh`**: no default **`/tmp/phoenix-generate`** — pass an HDFS work directory or set **`PHOENIX_PERF_HDFS_BASE`**. Optional **`cluster-env.sh`** in repo root is sourced automatically.
- **`load_data.sh`**: Phoenix/HBase paths overridable (**`PHOENIX_PSQL`**, **`PHOENIX_CLIENT_JAR`**, **`PHOENIX_BULKLOAD_LIBJARS`**, **`PHOENIX_BULKLOAD_HADOOP_CLASSPATH`**). **`date_dim`** is staged at **`${HDFS_WORK}/date_dim.txt`** instead of HDFS **`/tmp`**.
- **`ddl/CreateViews.sql`**: example views on **`store_sales`** and **`date_dim`** (valid Phoenix view grammar).
- **`setup_testenv.sh` / `runner/runTest.py`**: JMeter deploy path defaults to **`/root/phoenix-performance`**; override with **`PHOENIX_PERF_DEPLOY_BASE`** and **`PHOENIX_PERF_JMETER_JMX`**.

For a source tarball of this branch:

	git archive --format=tar.gz --prefix=phoenix-performance/ -o phoenix-performance-cluster.tar.gz HEAD
