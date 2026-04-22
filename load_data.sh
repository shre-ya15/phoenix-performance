#!/bin/sh

# Use the Phoenix bulk loader to load data.
# Data needs to have been generated using generate_data.sh prior to this step.
#
# Paths default to Hortonworks-style locations; override with cluster-env.sh or env vars
# (see cluster-env.sh.example for CDH).

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
if [ -f "$SCRIPT_DIR/cluster-env.sh" ]; then
	. "$SCRIPT_DIR/cluster-env.sh"
fi

# JDK 16+: HBase client probes java.nio.Bits via reflection (harmless warning if blocked; add-opens avoids it).
# Override or disable by exporting PHOENIX_BULKLOAD_JAVA_OPTS (empty string = no extra JVM flags).
if [ -z "${PHOENIX_BULKLOAD_JAVA_OPTS+x}" ]; then
	PHOENIX_BULKLOAD_JAVA_OPTS="--add-opens java.base/java.nio=ALL-UNNAMED"
fi
if [ -n "$PHOENIX_BULKLOAD_JAVA_OPTS" ]; then
	export HADOOP_CLIENT_OPTS="${HADOOP_CLIENT_OPTS:+${HADOOP_CLIENT_OPTS} }${PHOENIX_BULKLOAD_JAVA_OPTS}"
fi

PSQL=${PHOENIX_PSQL:-/usr/hdp/current/phoenix-client/bin/psql.py}
# Hortonworks-style psql.py supports: psql.py -t TABLE zk file.csv|file.sql
# CDH sqlline.py does not (-t is invalid). Use psql.py from the same bin/ when present.
PHOENIX_BIN=$(dirname "$PSQL")
PSQL_TABLE_OPS=$PSQL
if [ -x "$PHOENIX_BIN/psql.py" ]; then
	PSQL_TABLE_OPS=$PHOENIX_BIN/psql.py
elif [ -n "${PHOENIX_PSQL_TABLE:-}" ] && [ -x "${PHOENIX_PSQL_TABLE}" ]; then
	PSQL_TABLE_OPS=${PHOENIX_PSQL_TABLE}
else
	case "$PSQL" in
	*sqlline*)
		echo "ERROR: ${PSQL} is sqlline.py; seed CSV / table-scoped SQL need psql.py." >&2
		echo "Set PHOENIX_PSQL to psql.py, or install it next to sqlline (e.g. .../phoenix/bin/psql.py)." >&2
		exit 1
		;;
	esac
fi
CLIENT=${PHOENIX_CLIENT_JAR:-/usr/hdp/current/phoenix-client/phoenix-client.jar}
HADOOP_COMPAT_JAR=/usr/hdp/current/hbase-client/lib/hbase-hadoop-compat.jar
HADOOP2_COMPAT_JAR=/usr/hdp/current/hbase-client/lib/hbase-hadoop2-compat.jar
LIBJARS=${PHOENIX_BULKLOAD_LIBJARS:-"$HADOOP_COMPAT_JAR,$HADOOP2_COMPAT_JAR"}

# Jar containing org.apache.hbase.thirdparty.com.google.protobuf.* (often hbase-thirdparty on Apache tarballs;
# CDH may use another name or embed classes — discover by glob, then by scanning jars).
find_hbase_thirdparty_proto_jar() {
	for _g in \
		/opt/cloudera/parcels/CDH-*/lib/hbase/lib/hbase-thirdparty-*.jar \
		/opt/cloudera/parcels/CDH-*/lib/hbase/lib/hbase-shaded-protobuf-*.jar \
		/opt/cloudera/parcels/CDH-*/jars/hbase-thirdparty-*.jar \
		/opt/cloudera/parcels/CDH-*/jars/hbase-shaded-protobuf-*.jar
	do
		_cand=$(ls -1 $_g 2>/dev/null | head -1)
		if [ -f "$_cand" ]; then
			echo "$_cand"
			return 0
		fi
	done
	_pr=$(ls -1d /opt/cloudera/parcels/CDH-* 2>/dev/null | head -1)
	if [ -n "$_pr" ] && [ -d "$_pr/lib/hbase/lib" ]; then
		for _j in "$_pr"/lib/hbase/lib/*.jar; do
			[ -f "$_j" ] || continue
			jar tf "$_j" 2>/dev/null | grep -q 'org/apache/hbase/thirdparty/com/google/protobuf/ProtocolMessageEnum.class' || continue
			echo "$_j"
			return 0
		done
	fi
	if [ -n "$_pr" ] && [ -d "$_pr/jars" ]; then
		for _j in "$_pr"/jars/hbase*.jar; do
			[ -f "$_j" ] || continue
			jar tf "$_j" 2>/dev/null | grep -q 'org/apache/hbase/thirdparty/com/google/protobuf/ProtocolMessageEnum.class' || continue
			echo "$_j"
			return 0
		done
	fi
	return 1
}

_ht_auto=$(find_hbase_thirdparty_proto_jar) || _ht_auto=

# CsvBulkLoadTool -libjars must exist on disk. CDH uses versioned parcels (CDH-7.x.../jars), not .../parcels/CDH/jars.
_first_lib=$(echo "$LIBJARS" | cut -d, -f1)
if [ ! -f "$_first_lib" ]; then
	_c1=$(ls -1 /opt/cloudera/parcels/CDH-*/jars/hbase-hadoop-compat-*.jar 2>/dev/null | head -1)
	_c2=$(ls -1 /opt/cloudera/parcels/CDH-*/jars/hbase-hadoop2-compat-*.jar 2>/dev/null | head -1)
	if [ -f "$_c1" ] && [ -f "$_c2" ]; then
		echo "Auto-selected CDH parcel compat jars for -libjars (set PHOENIX_BULKLOAD_LIBJARS to override)." >&2
		LIBJARS="$_c1,$_c2"
		if [ -n "$_ht_auto" ]; then
			LIBJARS="${LIBJARS},${_ht_auto}"
			echo "Also added protobuf/thirdparty jar for -libjars: $_ht_auto" >&2
		fi
	else
		echo "ERROR: Missing hbase-hadoop*-compat jars. First path was: $_first_lib" >&2
		echo "Set PHOENIX_BULKLOAD_LIBJARS to comma-separated existing JARs (see cluster-env.sh.example)." >&2
		exit 1
	fi
elif [ -n "$_ht_auto" ]; then
	# User set LIBJARS but may have omitted thirdparty; append if not already listed.
	case ",${LIBJARS}," in
	*,"${_ht_auto}",*) ;;
	*)
		LIBJARS="${LIBJARS},${_ht_auto}"
		echo "Appended protobuf/thirdparty jar to -libjars: $_ht_auto" >&2
		;;
	esac
fi
HADOOP_CP_DEFAULT=/etc/hbase/conf:/usr/hdp/current/hbase-client/lib/hbase-protocol.jar
_proto2=$(echo "$HADOOP_CP_DEFAULT" | cut -d: -f2)
if [ ! -f "$_proto2" ]; then
	_hp=$(ls -1 /opt/cloudera/parcels/CDH-*/lib/hbase/lib/hbase-protocol-*.jar 2>/dev/null | head -1)
	if [ -f "$_hp" ]; then
		# SecurityInfo needs org.apache.hbase.thirdparty.com.google.protobuf (separate jar on some distros).
		if [ -n "$_ht_auto" ]; then
			HADOOP_CP_DEFAULT="/etc/hbase/conf:${_hp}:${_ht_auto}"
		else
			echo "WARN: No jar with org.apache.hbase.thirdparty protobuf found under CDH parcel (tried globs + jar tf scan)." >&2
			echo "      Set PHOENIX_BULKLOAD_HADOOP_CLASSPATH or PHOENIX_BULKLOAD_EXTRA_CLASSPATH. See cluster-env.sh.example." >&2
			HADOOP_CP_DEFAULT="/etc/hbase/conf:${_hp}"
		fi
	fi
fi
export HADOOP_CLASSPATH=${PHOENIX_BULKLOAD_HADOOP_CLASSPATH:-$HADOOP_CP_DEFAULT}
# Optional colon-separated append even when PHOENIX_BULKLOAD_HADOOP_CLASSPATH is set.
if [ -n "${PHOENIX_BULKLOAD_EXTRA_CLASSPATH:-}" ]; then
	export HADOOP_CLASSPATH="${HADOOP_CLASSPATH}:${PHOENIX_BULKLOAD_EXTRA_CLASSPATH}"
fi

function usage {
	echo "Usage: load_data.sh scale_factor zk [hdfs_work_directory]"
	echo "  hdfs_work_directory can be omitted if PHOENIX_PERF_HDFS_BASE is set."
	echo "Ex: load_data.sh 10 sandbox.hortonworks.com:2181:/hbase-unsecure /user/me/phoenix-tpcds"
	exit 1
}

SCALE=$1
ZOOKEEPER=$2
DIR=$3
if [ X"$SCALE" = "X" ]; then
	usage
fi
if [ X"$ZOOKEEPER" = "X" ]; then
	usage
fi
if [ X"$DIR" = "X" ]; then
	DIR=$PHOENIX_PERF_HDFS_BASE
fi
if [ X"$DIR" = "X" ]; then
	echo "ERROR: Pass hdfs_work_directory as the third argument or set PHOENIX_PERF_HDFS_BASE." >&2
	usage
fi

export LIBJARS

# Create the tables in Phoenix.
echo "Creating tables in Phoenix"
${PSQL} ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/CreateTables.sql

# Pre-split STORE_SALES 128 ways.
echo "Pre-splitting STORE_SALES"

# Ensure the table does not keep deleted records.
cat ${SCRIPT_DIR}/ddl/disableKeepDeleted | hbase shell

# Load some data so we can split the table.
${PSQL_TABLE_OPS} -t STORE_SALES ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/50kRecords.csv

# Run the split and balancer (see ddl/presplit; set PHOENIX_PERF_SKIP_PRESPLIT=1 to skip on HBase 2.x dev clusters)
if [ "${PHOENIX_PERF_SKIP_PRESPLIT:-0}" != "1" ]; then
	cat ${SCRIPT_DIR}/ddl/presplit | hbase shell
else
	echo "Skipping presplit (PHOENIX_PERF_SKIP_PRESPLIT=1)"
fi

# Delete the data we added
${PSQL_TABLE_OPS} -t STORE_SALES ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/DeleteFromStoreSales.sql

# Run a major compaction
cat ${SCRIPT_DIR}/ddl/majorCompactStoreSales | hbase shell

# Bulk load the tables.
TABLES="store_sales"
for t in $TABLES; do
	echo "Loading $t"
	hdfs dfs -ls ${DIR}/${SCALE}/${t} > /dev/null
	if [ $? -ne 0 ]; then
		echo "$t data is not generated"
		exit 1
	fi
	UCT=`echo $t | tr '[:lower:]' '[:upper:]'`
	INPUT=${DIR}/${SCALE}/${t}/${t}
	hadoop jar ${CLIENT} \
		org.apache.phoenix.mapreduce.CsvBulkLoadTool \
		-libjars ${LIBJARS} \
		--table ${UCT} \
		--input ${INPUT} \
		--zookeeper=${ZOOKEEPER} \
		-g \
		-d '|'
done

# Load date dimension (bundled file). Stage next to generated data on HDFS — not under /tmp.
DATE_DIM_HDFS=${DIR}/date_dim.txt
echo "Staging date_dim to ${DATE_DIM_HDFS}"
hdfs dfs -mkdir -p ${DIR}
hdfs dfs -put -f ${SCRIPT_DIR}/data/date_dim.txt ${DATE_DIM_HDFS}
hadoop jar ${CLIENT} \
	org.apache.phoenix.mapreduce.CsvBulkLoadTool \
	-libjars ${LIBJARS} \
	--table DATE_DIM \
	--input ${DATE_DIM_HDFS} \
	--zookeeper=${ZOOKEEPER} \
	-g \
	-d '|'

echo "Optional: apply indexes and views with Phoenix SQL:"
echo "  ${PSQL} ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/SecondaryStore.sql"
echo "  ${PSQL} ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/SecondaryCustomer.sql"
echo "  ${PSQL} ${ZOOKEEPER} ${SCRIPT_DIR}/ddl/CreateViews.sql"
