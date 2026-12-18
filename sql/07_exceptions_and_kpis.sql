-- 07_exceptions_and_kpis.sql
-- Close exceptions: items someone has to fix or explain before the period is signed off.
-- KPIs: DSO, DPO and the 30-day cash outlook.

CREATE OR REPLACE TABLE exceptions AS
-- Payables: same supplier, same invoice number, same amount entered more than once
SELECT 'AP_DUPLICATE_INVOICE' AS exception_id, 'Payables' AS area,
       s.vendor_name || ' invoice ' || i.invoice_num AS reference,
       MIN(i.invoice_amount) AS amount,
       'Entered ' || COUNT(*) || ' times (invoice IDs ' || string_agg(i.invoice_id::VARCHAR, ', ' ORDER BY i.invoice_id) || ')' AS detail
FROM ap_invoices i JOIN ap_suppliers s USING (vendor_id)
WHERE i.cancelled_date IS NULL AND i.gl_date <= getvariable('as_of')
GROUP BY s.vendor_name, i.vendor_id, i.invoice_num, i.invoice_amount
HAVING COUNT(*) > 1

UNION ALL
-- Payables: activity for a supplier that is disabled or end-dated before the invoice date
SELECT 'AP_PAYMENT_TO_INACTIVE_SUPPLIER', 'Payables',
       s.vendor_name || ' invoice ' || i.invoice_num, i.invoice_amount,
       'Supplier end-dated ' || COALESCE(s.end_date_active::VARCHAR, 'n/a') || '; invoice dated ' || i.invoice_date
FROM ap_invoices i JOIN ap_suppliers s USING (vendor_id)
WHERE i.gl_date <= getvariable('as_of')
  AND ((s.end_date_active IS NOT NULL AND i.invoice_date > s.end_date_active)
       OR (s.enabled_flag = 'N' AND s.end_date_active IS NULL))

UNION ALL
-- Payables to GL: validated invoices that were never accounted, so GL is understated
SELECT 'AP_NOT_TRANSFERRED_TO_GL', 'Payables / General Ledger',
       'Invoice ID ' || invoice_id, invoice_amount,
       'Accounting status ' || accounting_status || ', GL date ' || gl_date
FROM ap_invoices
WHERE accounting_status <> 'ACCOUNTED' AND gl_date <= getvariable('as_of') AND cancelled_date IS NULL

UNION ALL
-- Receivables: cash received but not applied to an invoice
SELECT 'AR_UNAPPLIED_RECEIPT', 'Receivables', receipt_number, amount,
       customer_name || ', unapplied for ' || days_unapplied || ' days'
FROM ar_unapplied

UNION ALL
-- Cash: same reference on both sides but different amounts. A difference divisible by 9 is the classic sign of transposed digits.
SELECT 'CASH_TRANSPOSITION', 'Cash Management', reference, bank_amount - gl_amount,
       'GL ' || gl_amount || ' vs bank ' || bank_amount ||
       CASE WHEN ((bank_amount - gl_amount) * 100)::BIGINT % 900 = 0 THEN ' (difference divisible by 9: likely transposed digits)' ELSE '' END
FROM cash_match WHERE match_status = 'AMOUNT_MISMATCH'

UNION ALL
-- Cash: bank fees on the statement that nobody booked
SELECT CASE WHEN trx_type = 'FEE' THEN 'CASH_UNRECORDED_BANK_FEE' ELSE 'CASH_UNRECORDED_BANK_ITEM' END,
       'Cash Management', reference, bank_amount,
       trx_type || ' on ' || bank_date || ' is on the bank statement but not in GL'
FROM cash_match WHERE match_status = 'NOT_RECORDED_IN_GL'

UNION ALL
-- General Ledger: journals saved in a period being closed but never posted
SELECT 'GL_UNPOSTED_JOURNAL', 'General Ledger', h.je_name, h.total_dr,
       h.je_source || ' / ' || h.je_category || ' journal, status ' || h.status || ', period ' || h.period_name
FROM gl_headers h
WHERE h.status <> 'P' AND h.effective_date <= getvariable('as_of');

CREATE OR REPLACE TABLE kpis AS
WITH w AS (SELECT getvariable('as_of') - INTERVAL 90 DAY AS start_d, getvariable('as_of') AS end_d),
rev AS (SELECT SUM(t.amount) AS v FROM ar_transactions t, w WHERE t.gl_date > w.start_d AND t.gl_date <= w.end_d),
pur AS (SELECT SUM(i.invoice_amount) AS v FROM ap_invoices i, w WHERE i.gl_date > w.start_d AND i.gl_date <= w.end_d),
ar AS (SELECT SUM(open_amount) AS v FROM ar_open),
ap AS (SELECT SUM(open_amount) AS v FROM ap_open)
SELECT 'Days Sales Outstanding (DSO)' AS kpi, ROUND(ar.v / rev.v * 90, 1) AS value, 'Open AR / last 90 days of invoicing x 90' AS formula FROM ar, rev
UNION ALL
SELECT 'Days Payable Outstanding (DPO)', ROUND(ap.v / pur.v * 90, 1), 'Open AP / last 90 days of supplier invoices x 90' FROM ap, pur
UNION ALL
SELECT 'GL cash balance', (SELECT balance FROM gl_account_balance WHERE account = '1010'), 'GL account 1010 as of run date'
UNION ALL
SELECT 'AR due in next 30 days', (SELECT COALESCE(SUM(open_amount), 0) FROM ar_open WHERE days_past_due BETWEEN -30 AND 0), 'Open AR with due date in the next 30 days'
UNION ALL
SELECT 'AR past due', (SELECT COALESCE(SUM(open_amount), 0) FROM ar_open WHERE days_past_due > 0), 'Open AR past its due date'
UNION ALL
SELECT 'AP due in next 30 days', (SELECT COALESCE(SUM(open_amount), 0) FROM ap_open WHERE days_past_due BETWEEN -30 AND 0), 'Open AP with due date in the next 30 days'
UNION ALL
SELECT 'Projected cash in 30 days',
       (SELECT balance FROM gl_account_balance WHERE account = '1010')
     + (SELECT COALESCE(SUM(open_amount), 0) FROM ar_open WHERE days_past_due BETWEEN -30 AND 0)
     - (SELECT COALESCE(SUM(open_amount), 0) FROM ap_open WHERE days_past_due BETWEEN -30 AND 0),
       'GL cash + AR due in 30 days - AP due in 30 days (before payroll)';
