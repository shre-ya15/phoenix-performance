-- Simple Phoenix views only (single-table SELECT * …). Run after STORE_SALES and DATE_DIM exist.
-- Secondary indexes (ddl/SecondaryStore.sql, ddl/SecondaryCustomer.sql) can be applied before or after.

DROP VIEW IF EXISTS v_store_sales_with_store;
CREATE VIEW v_store_sales_with_store
AS SELECT * FROM store_sales WHERE ss_store_sk IS NOT NULL;

DROP VIEW IF EXISTS v_date_dim_current_year;
CREATE VIEW v_date_dim_current_year
AS SELECT * FROM date_dim WHERE d_current_year = 'Y';
