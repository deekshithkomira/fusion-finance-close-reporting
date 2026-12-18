-- 03_general_ledger.sql
-- Trial balance for every period, from posted journals only.
-- Beginning balance = everything posted before the period; ending = beginning + debits - credits.

CREATE OR REPLACE TABLE trial_balance AS
WITH grid AS (
    SELECT p.period_name, p.period_num, p.start_date, p.end_date, c.ccid
    FROM gl_periods p CROSS JOIN (SELECT DISTINCT ccid FROM gl_posted) c
),
agg AS (
    SELECT g.period_name, g.period_num, g.ccid,
           SUM(CASE WHEN l.effective_date < g.start_date THEN l.dr - l.cr ELSE 0 END) AS beginning_balance,
           SUM(CASE WHEN l.effective_date >= g.start_date THEN l.dr ELSE 0 END)       AS period_dr,
           SUM(CASE WHEN l.effective_date >= g.start_date THEN l.cr ELSE 0 END)       AS period_cr
    FROM grid g
    LEFT JOIN gl_posted l ON l.ccid = g.ccid AND l.effective_date <= g.end_date
    GROUP BY ALL
)
SELECT a.period_name, a.period_num, c.account_string, c.account, c.cost_center, c.account_desc, c.account_type,
       COALESCE(a.beginning_balance, 0) AS beginning_balance,
       COALESCE(a.period_dr, 0) AS period_dr,
       COALESCE(a.period_cr, 0) AS period_cr,
       COALESCE(a.beginning_balance, 0) + COALESCE(a.period_dr, 0) - COALESCE(a.period_cr, 0) AS ending_balance
FROM agg a JOIN gl_ccid c USING (ccid)
ORDER BY a.period_num, c.account, c.cost_center;

-- Natural-account balances as of the run date (debit positive)
CREATE OR REPLACE TABLE gl_account_balance AS
SELECT account, any_value(account_desc) AS account_desc, any_value(account_type) AS account_type,
       SUM(dr - cr) AS balance
FROM gl_posted
WHERE effective_date <= getvariable('as_of')
GROUP BY account;

-- Income statement by month, the view a controller looks at first
CREATE OR REPLACE TABLE income_statement AS
SELECT p.period_name, p.period_num,
       SUM(CASE WHEN l.account_type = 'R' THEN l.cr - l.dr ELSE 0 END) AS revenue,
       SUM(CASE WHEN l.account_type = 'E' THEN l.dr - l.cr ELSE 0 END) AS expenses,
       SUM(CASE WHEN l.account_type = 'R' THEN l.cr - l.dr ELSE 0 END)
     - SUM(CASE WHEN l.account_type = 'E' THEN l.dr - l.cr ELSE 0 END) AS net_income
FROM gl_posted l JOIN gl_periods p ON l.effective_date BETWEEN p.start_date AND p.end_date
GROUP BY p.period_name, p.period_num
ORDER BY p.period_num;
