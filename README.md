# Oracle Fusion Month-End Close Reporting Pipeline

An automated pipeline that takes General Ledger, Payables, Receivables and Cash Management extracts
shaped like Oracle Fusion Cloud ERP tables and produces the reports a finance team needs to close the month:
trial balance, AP and AR aging, subledger-to-GL reconciliations, a bank reconciliation, cash flow, DSO/DPO,
and a list of exceptions that block sign-off.

One command runs the whole thing, checks the data before trusting it, and stops if the books don't balance.

```bash
python generate_data.py          # build the sample extract (synthetic data)
python run_pipeline.py --as-of 2026-06-30
```

> **About the data.** Everything here is synthetic, for a fictional utility services company (January to June 2026).
> Table and column names follow Oracle Fusion's naming (GL_JE_LINES, AP_INVOICES_ALL, AR_CASH_RECEIPTS_ALL,
> CE_STATEMENT_LINES and so on), trimmed to what close reporting needs, so the SQL reads the way it would against
> a real BI Publisher or BICC extract.

## What it does

```
data/raw/*.csv ──> extract ──> stage ──> validate ──> transform ──> publish
 (Fusion-style    (DuckDB,    (typed    (17 data     (GL, AP, AR,   (Excel close pack,
  extracts)        as text)    tables)   quality      Cash, KPIs,    HTML summary,
                                         checks)      exceptions)    run log)
```

| Step | What happens | File |
|---|---|---|
| Extract | Loads every CSV into a DuckDB warehouse as text, so a bad value fails loudly instead of becoming NULL | `run_pipeline.py` |
| Stage | Casts to typed tables with readable column names; builds `gl_posted` (posted journals + account string) | `sql/01_staging.sql` |
| Validate | 17 checks: every journal balances, lines point to valid accounts, payments never exceed invoices, bank statements chain from one month to the next, and more. Any error stops the run before a report is built | `sql/02_data_quality.sql` |
| General Ledger | Trial balance for every period (beginning, debits, credits, ending), account balances, monthly income statement | `sql/03_general_ledger.sql` |
| Payables | Open AP, aging by supplier (current / 1-30 / 31-60 / 61-90 / 90+), AP subledger vs GL 2000 | `sql/04_payables.sql` |
| Receivables | Open AR, aging by customer, unapplied cash, AR subledger vs GL 1200 and unapplied vs GL 2150 | `sql/05_receivables.sql` |
| Cash Management | Matches GL cash to bank statement lines on reference, classifies every unmatched item, proves adjusted bank = adjusted book | `sql/06_cash_management.sql` |
| Exceptions and KPIs | Items that need action before sign-off; DSO, DPO and a 30-day cash outlook | `sql/07_exceptions_and_kpis.sql` |
| Publish | `output/close_pack_Jun-26.xlsx` (13 tabs), `output/close_pack_Jun-26.html`, and a line in `output/run_log.jsonl` | `run_pipeline.py` |

## Results on the sample data (June 2026 close)

**Bank reconciliation: ties to $0.00**

| | |
|---|---:|
| Bank statement balance, June 30 | 2,282,531.74 |
| + Deposits in transit (7) | 66,935.66 |
| − Outstanding payments (7) | (59,290.49) |
| **Adjusted bank balance** | **2,290,176.91** |
| GL cash balance (1010) | 2,290,497.13 |
| − June bank fee not booked | (338.22) |
| + Receipt keyed $18.00 short (transposed digits) | 18.00 |
| **Adjusted book balance** | **2,290,176.91** |

**AP subledger vs GL:** $18,435.70 apart, and all of it is three June invoices that were validated in Payables
but never accounted. **AR vs GL:** ties exactly.

**KPIs:** DSO 51.4 days, DPO 39.2 days.

## Exceptions it catches

The sample data has seven kinds of real-world close problems planted in it on purpose (listed in
`data/raw/planted_issues.json`). The pipeline reports every one, and nothing else:

| Exception | Area | Why it matters |
|---|---|---|
| Duplicate supplier invoice (same supplier, number and amount), both paid | Payables | Money paid twice |
| Invoice entered and paid for a supplier end-dated before the invoice | Payables | Control failure; possible fraud |
| Invoices validated but not accounted / transferred to GL | Payables, GL | GL liabilities and expenses understated |
| Customer cash received but not applied to any invoice | Receivables | Customer looks past due when they've paid |
| Receipt keyed at a different amount than the bank deposit | Cash Management | Difference divisible by 9 is flagged as likely transposed digits |
| Bank fee on the statement but not booked in GL | Cash Management | Cash overstated in GL |
| Period-end accrual journal saved but not posted | General Ledger | Expense missing from the trial balance |

## Tests

```bash
python -m pytest -q      # 24 passed
```

Each test run generates fresh data with four different random seeds, runs the full pipeline, and checks that:
every planted issue is reported and nothing else; the bank rec and AP recon fully explain their differences;
AR ties to GL; the trial balance balances in every period; and the close pack files are written.

## Run it on a schedule

The pipeline is one command with a date, so any scheduler can run it. For example, a cron entry that runs at
6:00 AM on the first five business days of each month:

```
0 6 1-7 * 1-5  cd /path/to/fusion-finance-close-reporting && .venv/bin/python run_pipeline.py --as-of $(date -v-1d +\%Y-\%m-\%d)
```

The companion project [finance-pipeline-spark-airflow](https://github.com/deekshithkomira/finance-pipeline-spark-airflow) takes the same close
logic end to end: an operational database, incremental PySpark extracts into a data lake, a star-schema warehouse,
Apache Airflow scheduling and Datadog monitoring, at over a million GL lines.

## Setup

```bash
python3.12 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python generate_data.py && python run_pipeline.py
```

Built with Python, DuckDB (SQL), pandas and openpyxl.
