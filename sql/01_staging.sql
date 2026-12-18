-- 01_staging.sql
-- Turn the raw text extracts (raw_*) into typed staging tables.
-- Everything lands as VARCHAR first so a bad value fails here, loudly, instead of silently becoming NULL.

CREATE OR REPLACE TABLE gl_ccid AS
SELECT CODE_COMBINATION_ID::BIGINT AS ccid,
       SEGMENT2               AS cost_center,
       SEGMENT3               AS account,
       CONCATENATED_SEGMENTS  AS account_string,
       ACCOUNT_TYPE           AS account_type,
       DESCRIPTION            AS account_desc,
       COST_CENTER_NAME       AS cost_center_name
FROM raw_GL_CODE_COMBINATIONS;

CREATE OR REPLACE TABLE gl_periods AS
SELECT PERIOD_NAME AS period_name, PERIOD_NUM::INT AS period_num,
       START_DATE::DATE AS start_date, END_DATE::DATE AS end_date, CLOSING_STATUS AS closing_status
FROM raw_GL_PERIODS;

CREATE OR REPLACE TABLE gl_headers AS
SELECT JE_HEADER_ID::BIGINT AS je_header_id, JE_SOURCE AS je_source, JE_CATEGORY AS je_category,
       NAME AS je_name, STATUS AS status, PERIOD_NAME AS period_name,
       DEFAULT_EFFECTIVE_DATE::DATE AS effective_date,
       RUNNING_TOTAL_DR::DECIMAL(18,2) AS total_dr, RUNNING_TOTAL_CR::DECIMAL(18,2) AS total_cr
FROM raw_GL_JE_HEADERS;

CREATE OR REPLACE TABLE gl_lines AS
SELECT l.JE_HEADER_ID::BIGINT AS je_header_id,
       l.JE_LINE_NUM::INT AS line_num,
       l.CODE_COMBINATION_ID::BIGINT AS ccid,
       l.EFFECTIVE_DATE::DATE AS effective_date,
       l.PERIOD_NAME AS period_name,
       COALESCE(NULLIF(l.ACCOUNTED_DR, '')::DECIMAL(18,2), 0) AS dr,
       COALESCE(NULLIF(l.ACCOUNTED_CR, '')::DECIMAL(18,2), 0) AS cr,
       l.REFERENCE_1 AS reference,
       l.DESCRIPTION AS line_desc
FROM raw_GL_JE_LINES l;

-- Posted GL lines with the account string attached: the base for every GL number in the pack
CREATE OR REPLACE VIEW gl_posted AS
SELECT l.*, h.je_source, h.je_category, h.je_name, c.account, c.cost_center, c.account_type, c.account_desc
FROM gl_lines l
JOIN gl_headers h USING (je_header_id)
JOIN gl_ccid c USING (ccid)
WHERE h.status = 'P';

CREATE OR REPLACE TABLE ap_suppliers AS
SELECT VENDOR_ID::BIGINT AS vendor_id, SEGMENT1 AS supplier_number, VENDOR_NAME AS vendor_name,
       PAYMENT_METHOD_CODE AS payment_method, TERMS_DAYS::INT AS terms_days,
       ENABLED_FLAG AS enabled_flag, NULLIF(END_DATE_ACTIVE, '')::DATE AS end_date_active
FROM raw_POZ_SUPPLIERS;

CREATE OR REPLACE TABLE ap_invoices AS
SELECT INVOICE_ID::BIGINT AS invoice_id, INVOICE_NUM AS invoice_num, VENDOR_ID::BIGINT AS vendor_id,
       INVOICE_DATE::DATE AS invoice_date, GL_DATE::DATE AS gl_date, DUE_DATE::DATE AS due_date,
       INVOICE_AMOUNT::DECIMAL(18,2) AS invoice_amount, DIST_ACCOUNT AS dist_account,
       DIST_COST_CENTER AS dist_cost_center, VALIDATION_STATUS AS validation_status,
       ACCOUNTING_STATUS AS accounting_status, NULLIF(CANCELLED_DATE, '')::DATE AS cancelled_date
FROM raw_AP_INVOICES_ALL;

CREATE OR REPLACE TABLE ap_checks AS
SELECT CHECK_ID::BIGINT AS check_id, CHECK_NUMBER AS check_number, VENDOR_ID::BIGINT AS vendor_id,
       CHECK_DATE::DATE AS check_date, AMOUNT::DECIMAL(18,2) AS amount,
       PAYMENT_METHOD_CODE AS payment_method, STATUS_LOOKUP_CODE AS status
FROM raw_AP_CHECKS_ALL;

CREATE OR REPLACE TABLE ap_invoice_payments AS
SELECT INVOICE_PAYMENT_ID::BIGINT AS invoice_payment_id, INVOICE_ID::BIGINT AS invoice_id,
       CHECK_ID::BIGINT AS check_id, AMOUNT::DECIMAL(18,2) AS amount,
       ACCOUNTING_DATE::DATE AS accounting_date
FROM raw_AP_INVOICE_PAYMENTS_ALL;

CREATE OR REPLACE TABLE ar_customers AS
SELECT CUST_ACCOUNT_ID::BIGINT AS customer_id, ACCOUNT_NUMBER AS account_number,
       ACCOUNT_NAME AS customer_name, CUSTOMER_CLASS_CODE AS customer_class
FROM raw_HZ_CUST_ACCOUNTS;

CREATE OR REPLACE TABLE ar_transactions AS
SELECT CUSTOMER_TRX_ID::BIGINT AS customer_trx_id, TRX_NUMBER AS trx_number,
       BILL_TO_CUSTOMER_ID::BIGINT AS customer_id, TRX_DATE::DATE AS trx_date, GL_DATE::DATE AS gl_date,
       DUE_DATE::DATE AS due_date, AMOUNT_DUE_ORIGINAL::DECIMAL(18,2) AS amount,
       REVENUE_ACCOUNT AS revenue_account, POSTED_FLAG AS posted_flag
FROM raw_RA_CUSTOMER_TRX_ALL;

CREATE OR REPLACE TABLE ar_receipts AS
SELECT CASH_RECEIPT_ID::BIGINT AS cash_receipt_id, RECEIPT_NUMBER AS receipt_number,
       PAY_FROM_CUSTOMER::BIGINT AS customer_id, RECEIPT_DATE::DATE AS receipt_date,
       GL_DATE::DATE AS gl_date, AMOUNT::DECIMAL(18,2) AS amount, STATUS AS status
FROM raw_AR_CASH_RECEIPTS_ALL;

CREATE OR REPLACE TABLE ar_applications AS
SELECT RECEIVABLE_APPLICATION_ID::BIGINT AS application_id, CASH_RECEIPT_ID::BIGINT AS cash_receipt_id,
       NULLIF(APPLIED_CUSTOMER_TRX_ID, '')::BIGINT AS customer_trx_id,
       AMOUNT_APPLIED::DECIMAL(18,2) AS amount_applied, GL_DATE::DATE AS gl_date, STATUS AS status
FROM raw_AR_RECEIVABLE_APPLICATIONS_ALL;

CREATE OR REPLACE TABLE ce_statement_headers AS
SELECT STATEMENT_HEADER_ID::BIGINT AS statement_header_id, BANK_ACCOUNT_ID::BIGINT AS bank_account_id,
       STATEMENT_NUMBER AS statement_number, STATEMENT_DATE::DATE AS statement_date,
       OPENING_BALANCE::DECIMAL(18,2) AS opening_balance, CLOSING_BALANCE::DECIMAL(18,2) AS closing_balance
FROM raw_CE_STATEMENT_HEADERS;

CREATE OR REPLACE TABLE ce_statement_lines AS
SELECT STATEMENT_LINE_ID::BIGINT AS statement_line_id, STATEMENT_HEADER_ID::BIGINT AS statement_header_id,
       BOOKING_DATE::DATE AS booking_date,
       CASE FLOW_INDICATOR WHEN 'CRDT' THEN AMOUNT::DECIMAL(18,2) ELSE -AMOUNT::DECIMAL(18,2) END AS amount,
       TRX_TYPE AS trx_type, CUSTOMER_REFERENCE AS reference
FROM raw_CE_STATEMENT_LINES;
