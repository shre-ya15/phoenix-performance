-- ASYNC: avoids client scan timeouts on large tables (see SecondaryStore.sql).
CREATE INDEX
   customer_index
ON
   store_sales (ss_customer_sk) include (ss_sold_date_sk) ASYNC;
