-- 06_cash_management.sql
-- Bank reconciliation: match GL cash (account 1010) to bank statement lines on the shared reference
-- (receipt number, payment number, payroll or fee reference), then prove the two balances agree.

CREATE OR REPLACE TABLE cash_match AS
WITH gl AS (
    SELECT reference, SUM(dr - cr) AS gl_amount, MIN(effective_date) AS gl_date, any_value(je_source) AS je_source
    FROM gl_posted
    WHERE account = '1010' AND effective_date <= getvariable('as_of') AND reference <> 'OPENING'
    GROUP BY reference
),
bank AS (
    SELECT reference, SUM(amount) AS bank_amount, MIN(booking_date) AS bank_date, any_value(trx_type) AS trx_type
    FROM ce_statement_lines
    WHERE booking_date <= getvariable('as_of')
    GROUP BY reference
)
SELECT COALESCE(gl.reference, bank.reference) AS reference,
       gl.gl_date, gl.gl_amount, bank.bank_date, bank.bank_amount, bank.trx_type, gl.je_source,
       CASE
           WHEN gl.reference IS NOT NULL AND bank.reference IS NOT NULL AND gl.gl_amount = bank.bank_amount THEN 'MATCHED'
           WHEN gl.reference IS NOT NULL AND bank.reference IS NOT NULL THEN 'AMOUNT_MISMATCH'
           WHEN bank.reference IS NULL AND gl.gl_amount > 0 THEN 'DEPOSIT_IN_TRANSIT'
           WHEN bank.reference IS NULL THEN 'OUTSTANDING_PAYMENT'
           ELSE 'NOT_RECORDED_IN_GL'
       END AS match_status
FROM gl FULL OUTER JOIN bank ON gl.reference = bank.reference;

-- The reconciliation statement: adjusted bank balance must equal adjusted book balance
CREATE OR REPLACE TABLE bank_rec AS
-- bank balance on the as-of date = first opening balance + all lines booked up to that date
-- (works for any date, not only statement dates)
WITH b AS (SELECT (SELECT opening_balance FROM ce_statement_headers ORDER BY statement_date LIMIT 1)
                + (SELECT COALESCE(SUM(amount), 0) FROM ce_statement_lines WHERE booking_date <= getvariable('as_of'))
                  AS closing_balance),
g AS (SELECT balance FROM gl_account_balance WHERE account = '1010'),
m AS (SELECT
        SUM(CASE WHEN match_status = 'DEPOSIT_IN_TRANSIT' THEN gl_amount ELSE 0 END)        AS deposits_in_transit,
        SUM(CASE WHEN match_status = 'OUTSTANDING_PAYMENT' THEN gl_amount ELSE 0 END)       AS outstanding_payments,
        SUM(CASE WHEN match_status = 'NOT_RECORDED_IN_GL' THEN bank_amount ELSE 0 END)      AS bank_items_not_in_gl,
        SUM(CASE WHEN match_status = 'AMOUNT_MISMATCH' THEN bank_amount - gl_amount ELSE 0 END) AS amount_corrections
      FROM cash_match)
SELECT b.closing_balance                                              AS bank_statement_balance,
       m.deposits_in_transit,
       m.outstanding_payments,
       b.closing_balance + m.deposits_in_transit + m.outstanding_payments AS adjusted_bank_balance,
       g.balance                                                      AS gl_cash_balance,
       m.bank_items_not_in_gl,
       m.amount_corrections,
       g.balance + m.bank_items_not_in_gl + m.amount_corrections      AS adjusted_gl_balance,
       (b.closing_balance + m.deposits_in_transit + m.outstanding_payments)
     - (g.balance + m.bank_items_not_in_gl + m.amount_corrections)    AS unreconciled_difference
FROM b, g, m;

-- Cash movement by month and source, from the GL cash account
CREATE OR REPLACE TABLE cash_flow AS
SELECT p.period_name, p.period_num,
       SUM(CASE WHEN l.je_source = 'Receivables' THEN l.dr - l.cr ELSE 0 END)      AS customer_receipts,
       SUM(CASE WHEN l.je_source = 'Payables' THEN l.dr - l.cr ELSE 0 END)         AS supplier_payments,
       SUM(CASE WHEN l.je_source = 'Payroll' THEN l.dr - l.cr ELSE 0 END)          AS payroll,
       SUM(CASE WHEN l.je_source = 'Cash Management' THEN l.dr - l.cr ELSE 0 END)  AS bank_charges,
       SUM(CASE WHEN l.je_category <> 'Opening Balance' THEN l.dr - l.cr ELSE 0 END) AS net_change
FROM gl_posted l JOIN gl_periods p ON l.effective_date BETWEEN p.start_date AND p.end_date
WHERE l.account = '1010'
GROUP BY p.period_name, p.period_num
ORDER BY p.period_num;
