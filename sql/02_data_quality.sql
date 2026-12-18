-- 02_data_quality.sql
-- Data quality checks run before any report is built.
-- Each row is one check: how many records fail it, and whether a failure stops the run (error) or is only reported (warn).
-- These test whether the DATA is usable. Business problems (duplicates, unposted items) are found later, in exceptions.

CREATE OR REPLACE TABLE dq_results AS
SELECT * FROM (
    SELECT 'GL journal lines point to a valid account combination' AS check_name, 'error' AS severity,
           COUNT(*) AS failed_rows
    FROM gl_lines l LEFT JOIN gl_ccid c USING (ccid) WHERE c.ccid IS NULL
  UNION ALL
    SELECT 'GL journal lines belong to a journal header', 'error', COUNT(*)
    FROM gl_lines l LEFT JOIN gl_headers h USING (je_header_id) WHERE h.je_header_id IS NULL
  UNION ALL
    SELECT 'Every journal balances (debits = credits)', 'error', COUNT(*)
    FROM (SELECT je_header_id FROM gl_lines GROUP BY 1 HAVING SUM(dr) <> SUM(cr))
  UNION ALL
    SELECT 'Journal header totals match their lines', 'error', COUNT(*)
    FROM (SELECT h.je_header_id FROM gl_headers h JOIN gl_lines l USING (je_header_id)
          GROUP BY h.je_header_id, h.total_dr HAVING SUM(l.dr) <> h.total_dr)
  UNION ALL
    SELECT 'GL dates fall inside a defined period', 'error', COUNT(*)
    FROM gl_lines l LEFT JOIN gl_periods p ON l.effective_date BETWEEN p.start_date AND p.end_date
    WHERE p.period_name IS NULL
  UNION ALL
    SELECT 'AP invoice IDs are unique', 'error', COUNT(*) - COUNT(DISTINCT invoice_id) FROM ap_invoices
  UNION ALL
    SELECT 'AP invoices reference an existing supplier', 'error', COUNT(*)
    FROM ap_invoices i LEFT JOIN ap_suppliers s USING (vendor_id) WHERE s.vendor_id IS NULL
  UNION ALL
    SELECT 'AP invoice amounts are positive', 'error', COUNT(*) FROM ap_invoices WHERE invoice_amount <= 0
  UNION ALL
    SELECT 'AP payments do not exceed the invoice amount', 'error', COUNT(*)
    FROM (SELECT p.invoice_id FROM ap_invoice_payments p JOIN ap_invoices i USING (invoice_id)
          GROUP BY p.invoice_id, i.invoice_amount HAVING SUM(p.amount) > i.invoice_amount)
  UNION ALL
    SELECT 'AP payment lines add up to the payment amount', 'error', COUNT(*)
    FROM (SELECT c.check_id FROM ap_checks c JOIN ap_invoice_payments p USING (check_id)
          GROUP BY c.check_id, c.amount HAVING SUM(p.amount) <> c.amount)
  UNION ALL
    SELECT 'AR transaction IDs are unique', 'error', COUNT(*) - COUNT(DISTINCT customer_trx_id) FROM ar_transactions
  UNION ALL
    SELECT 'AR transactions reference an existing customer', 'error', COUNT(*)
    FROM ar_transactions t LEFT JOIN ar_customers c USING (customer_id) WHERE c.customer_id IS NULL
  UNION ALL
    SELECT 'AR applications do not exceed the invoice amount', 'error', COUNT(*)
    FROM (SELECT a.customer_trx_id FROM ar_applications a JOIN ar_transactions t USING (customer_trx_id)
          WHERE a.status = 'APP' GROUP BY a.customer_trx_id, t.amount HAVING SUM(a.amount_applied) > t.amount)
  UNION ALL
    SELECT 'Receipt numbers are unique', 'error', COUNT(*) - COUNT(DISTINCT receipt_number) FROM ar_receipts
  UNION ALL
    SELECT 'Bank statements chain (opening = prior closing)', 'error', COUNT(*)
    FROM (SELECT opening_balance, LAG(closing_balance) OVER (ORDER BY statement_date) AS prior_close
          FROM ce_statement_headers) WHERE prior_close IS NOT NULL AND prior_close <> opening_balance
  UNION ALL
    SELECT 'Bank statement lines add up to the closing balance', 'error', COUNT(*)
    FROM (SELECT h.statement_header_id FROM ce_statement_headers h
          LEFT JOIN ce_statement_lines l USING (statement_header_id)
          GROUP BY h.statement_header_id, h.opening_balance, h.closing_balance
          HAVING h.opening_balance + COALESCE(SUM(l.amount), 0) <> h.closing_balance)
  UNION ALL
    SELECT 'Bank lines carry a reference for matching', 'warn', COUNT(*)
    FROM ce_statement_lines WHERE reference IS NULL OR reference = ''
);
