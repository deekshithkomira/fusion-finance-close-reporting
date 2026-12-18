-- 04_payables.sql
-- Open AP as of the run date, aging by supplier, and the AP subledger to GL reconciliation.

CREATE OR REPLACE TABLE ap_open AS
SELECT i.invoice_id, i.invoice_num, i.vendor_id, s.vendor_name, i.invoice_date, i.gl_date, i.due_date,
       i.invoice_amount, i.accounting_status,
       COALESCE(p.paid, 0) AS paid_amount,
       i.invoice_amount - COALESCE(p.paid, 0) AS open_amount,
       getvariable('as_of') - i.due_date AS days_past_due
FROM ap_invoices i
JOIN ap_suppliers s USING (vendor_id)
LEFT JOIN (SELECT invoice_id, SUM(amount) AS paid FROM ap_invoice_payments
           WHERE accounting_date <= getvariable('as_of') GROUP BY 1) p USING (invoice_id)
WHERE i.gl_date <= getvariable('as_of') AND i.cancelled_date IS NULL
  AND i.invoice_amount - COALESCE(p.paid, 0) <> 0;

CREATE OR REPLACE TABLE ap_aging AS
SELECT vendor_name,
       SUM(CASE WHEN days_past_due <= 0 THEN open_amount ELSE 0 END)                AS current_amt,
       SUM(CASE WHEN days_past_due BETWEEN 1 AND 30 THEN open_amount ELSE 0 END)    AS days_1_30,
       SUM(CASE WHEN days_past_due BETWEEN 31 AND 60 THEN open_amount ELSE 0 END)   AS days_31_60,
       SUM(CASE WHEN days_past_due BETWEEN 61 AND 90 THEN open_amount ELSE 0 END)   AS days_61_90,
       SUM(CASE WHEN days_past_due > 90 THEN open_amount ELSE 0 END)                AS days_over_90,
       SUM(open_amount) AS total_open,
       COUNT(*) AS open_invoices
FROM ap_open
GROUP BY vendor_name
ORDER BY total_open DESC;

-- AP subledger vs GL control account 2000 (a liability, so GL balance is a credit: flip the sign)
CREATE OR REPLACE TABLE ap_gl_recon AS
WITH sub AS (SELECT SUM(open_amount) AS subledger_open,
                    SUM(CASE WHEN accounting_status <> 'ACCOUNTED' THEN open_amount ELSE 0 END) AS not_in_gl
             FROM ap_open),
gl AS (SELECT -balance AS gl_balance FROM gl_account_balance WHERE account = '2000')
SELECT 'Accounts Payable (2000)' AS control_account,
       sub.subledger_open, gl.gl_balance,
       sub.subledger_open - gl.gl_balance AS difference,
       sub.not_in_gl AS explained_by_unaccounted_invoices,
       sub.subledger_open - gl.gl_balance - sub.not_in_gl AS unexplained_difference
FROM sub, gl;
