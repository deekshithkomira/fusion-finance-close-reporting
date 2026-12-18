-- 05_receivables.sql
-- Open AR as of the run date, aging by customer, unapplied cash, and the AR subledger to GL reconciliation.

CREATE OR REPLACE TABLE ar_open AS
SELECT t.customer_trx_id, t.trx_number, t.customer_id, c.customer_name, t.trx_date, t.due_date, t.amount,
       COALESCE(a.applied, 0) AS applied_amount,
       t.amount - COALESCE(a.applied, 0) AS open_amount,
       getvariable('as_of') - t.due_date AS days_past_due
FROM ar_transactions t
JOIN ar_customers c USING (customer_id)
LEFT JOIN (SELECT customer_trx_id, SUM(amount_applied) AS applied FROM ar_applications
           WHERE status = 'APP' AND gl_date <= getvariable('as_of') GROUP BY 1) a USING (customer_trx_id)
WHERE t.gl_date <= getvariable('as_of')
  AND t.amount - COALESCE(a.applied, 0) <> 0;

CREATE OR REPLACE TABLE ar_aging AS
SELECT customer_name,
       SUM(CASE WHEN days_past_due <= 0 THEN open_amount ELSE 0 END)                AS current_amt,
       SUM(CASE WHEN days_past_due BETWEEN 1 AND 30 THEN open_amount ELSE 0 END)    AS days_1_30,
       SUM(CASE WHEN days_past_due BETWEEN 31 AND 60 THEN open_amount ELSE 0 END)   AS days_31_60,
       SUM(CASE WHEN days_past_due BETWEEN 61 AND 90 THEN open_amount ELSE 0 END)   AS days_61_90,
       SUM(CASE WHEN days_past_due > 90 THEN open_amount ELSE 0 END)                AS days_over_90,
       SUM(open_amount) AS total_open,
       COUNT(*) AS open_invoices
FROM ar_open
GROUP BY customer_name
ORDER BY total_open DESC;

CREATE OR REPLACE TABLE ar_unapplied AS
SELECT r.receipt_number, c.customer_name, r.receipt_date, r.amount,
       getvariable('as_of') - r.receipt_date AS days_unapplied
FROM ar_receipts r JOIN ar_customers c USING (customer_id)
WHERE r.status = 'UNAPP' AND r.gl_date <= getvariable('as_of');

-- AR subledger vs GL control account 1200, and unapplied cash vs GL 2150
CREATE OR REPLACE TABLE ar_gl_recon AS
SELECT 'Accounts Receivable (1200)' AS control_account,
       (SELECT SUM(open_amount) FROM ar_open) AS subledger_open,
       (SELECT balance FROM gl_account_balance WHERE account = '1200') AS gl_balance,
       (SELECT SUM(open_amount) FROM ar_open)
     - (SELECT balance FROM gl_account_balance WHERE account = '1200') AS difference
UNION ALL
SELECT 'Unapplied Receipts (2150)',
       COALESCE((SELECT SUM(amount) FROM ar_unapplied), 0),
       COALESCE((SELECT -balance FROM gl_account_balance WHERE account = '2150'), 0),
       COALESCE((SELECT SUM(amount) FROM ar_unapplied), 0)
     - COALESCE((SELECT -balance FROM gl_account_balance WHERE account = '2150'), 0);
