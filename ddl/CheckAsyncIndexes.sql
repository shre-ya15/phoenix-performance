-- At the sqlline prompt (best):  !indexes STORE_SALES
--
-- If you use this file and get "Undefined column", run: SELECT * FROM SYSTEM.CATALOG LIMIT 1;
-- to see which columns exist, then filter by TABLE_NAME.
SELECT *
FROM SYSTEM.CATALOG
WHERE TABLE_NAME IN ('STORE_SALES', 'STORE_INDEX', 'CUSTOMER_INDEX')
LIMIT 200;
