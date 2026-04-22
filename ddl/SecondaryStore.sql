-- ASYNC: large STORE_SALES scans exceed default HBase rpcTimeout (60s) during sync index build.
-- If you see ERROR 1013 (STORE_INDEX already exists), run ddl/DropSecondaryIndexes.sql first.
CREATE INDEX
   store_index
ON
   store_sales (ss_store_sk) include (ss_sold_date_sk, ss_net_paid, ss_net_profit) ASYNC;
