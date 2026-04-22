-- Run in sqlline if a previous CREATE INDEX left metadata behind (ERROR 1013 Table already exists / STORE_INDEX).
-- Run one statement at a time if the second index was never created.
DROP INDEX store_index ON store_sales;
DROP INDEX customer_index ON store_sales;
