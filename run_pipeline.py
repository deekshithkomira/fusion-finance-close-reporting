"""
Month-end close reporting pipeline for Oracle Fusion-style finance extracts.

Steps (each one logged with its duration and row counts):
  1. extract   - load every CSV extract in data/raw into a DuckDB warehouse as text
  2. stage     - cast to typed staging tables              (sql/01_staging.sql)
  3. validate  - run data quality checks; stop on any error (sql/02_data_quality.sql)
  4. transform - GL, AP, AR and Cash Management logic       (sql/03 to sql/07)
  5. publish   - write the close pack (Excel + HTML) and a run log to output/

Usage:
    python run_pipeline.py --as-of 2026-06-30
    python run_pipeline.py --as-of 2026-05-31 --raw data/raw --out output
"""
import argparse
import glob
import html
import json
import os
import sys
import time
from datetime import datetime

import duckdb
import pandas as pd

HERE = os.path.dirname(os.path.abspath(__file__))
SQL_DIR = os.path.join(HERE, "sql")

REPORTS = [
    # sheet name, table, order by
    ("Summary KPIs", "kpis", None),
    ("Exceptions", "exceptions", "area, exception_id"),
    ("Bank Reconciliation", "bank_rec", None),
    ("AP to GL Recon", "ap_gl_recon", None),
    ("AR to GL Recon", "ar_gl_recon", None),
    ("Trial Balance", "trial_balance", "account, cost_center"),
    ("Income Statement", "income_statement", "period_num"),
    ("AP Aging", "ap_aging", "total_open DESC"),
    ("AR Aging", "ar_aging", "total_open DESC"),
    ("Unapplied Cash", "ar_unapplied", "receipt_date"),
    ("Cash Flow", "cash_flow", "period_num"),
    ("Cash Match Detail", "cash_match", "match_status, reference"),
    ("Data Quality", "dq_results", None),
]


class Run:
    def __init__(self, as_of, out):
        self.as_of = as_of
        self.out = out
        self.started = datetime.now()
        self.steps = []

    def step(self, name, fn):
        t0 = time.perf_counter()
        print(f"[{datetime.now():%H:%M:%S}] {name} ...", flush=True)
        detail = fn()
        secs = round(time.perf_counter() - t0, 2)
        self.steps.append({"step": name, "seconds": secs, **(detail or {})})
        print(f"           done in {secs}s {detail or ''}", flush=True)

    def log(self, status, extra=None):
        os.makedirs(self.out, exist_ok=True)
        rec = {"run_started": self.started.isoformat(timespec="seconds"), "as_of": self.as_of,
               "status": status, "steps": self.steps, **(extra or {})}
        with open(os.path.join(self.out, "run_log.jsonl"), "a") as f:
            f.write(json.dumps(rec, default=str) + "\n")


def run_sql_file(con, name):
    with open(os.path.join(SQL_DIR, name)) as f:
        con.execute(f.read())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--as-of", default="2026-06-30", help="period-end date the close pack is run for")
    ap.add_argument("--raw", default=os.path.join(HERE, "data", "raw"))
    ap.add_argument("--out", default=os.path.join(HERE, "output"))
    ap.add_argument("--db", default=os.path.join(HERE, "data", "warehouse.duckdb"))
    a = ap.parse_args()

    run = Run(a.as_of, a.out)
    if os.path.exists(a.db):
        os.remove(a.db)
    con = duckdb.connect(a.db)
    con.execute(f"SET VARIABLE as_of = DATE '{a.as_of}'")

    def extract():
        files = sorted(glob.glob(os.path.join(a.raw, "*.csv")))
        if not files:
            raise SystemExit(f"No extracts found in {a.raw}. Run generate_data.py first.")
        counts = {}
        for path in files:
            t = os.path.splitext(os.path.basename(path))[0]
            con.execute(f"CREATE OR REPLACE TABLE raw_{t} AS SELECT * FROM read_csv(?, header=true, all_varchar=true)", [path])
            counts[t] = con.execute(f"SELECT COUNT(*) FROM raw_{t}").fetchone()[0]
        return {"tables": len(counts), "rows": sum(counts.values())}

    def stage():
        run_sql_file(con, "01_staging.sql")
        return {"gl_lines": con.execute("SELECT COUNT(*) FROM gl_lines").fetchone()[0]}

    def validate():
        run_sql_file(con, "02_data_quality.sql")
        dq = con.execute("SELECT * FROM dq_results").df()
        failed = dq[(dq.failed_rows > 0) & (dq.severity == "error")]
        if len(failed):
            print(failed.to_string(index=False))
            run.log("failed_data_quality", {"failed_checks": failed.check_name.tolist()})
            raise SystemExit("Data quality checks failed. Close pack not published.")
        return {"checks": len(dq), "warnings": int(((dq.failed_rows > 0) & (dq.severity == "warn")).sum())}

    def transform():
        for f in ["03_general_ledger.sql", "04_payables.sql", "05_receivables.sql",
                  "06_cash_management.sql", "07_exceptions_and_kpis.sql"]:
            run_sql_file(con, f)
        tb = con.execute(f"""SELECT SUM(period_dr) - SUM(period_cr) FROM trial_balance
                              WHERE period_name = (SELECT period_name FROM gl_periods
                                                   WHERE DATE '{a.as_of}' BETWEEN start_date AND end_date)""").fetchone()[0]
        if tb != 0:
            raise SystemExit(f"Trial balance does not balance: off by {tb}")
        rec = con.execute("SELECT unreconciled_difference FROM bank_rec").fetchone()[0]
        return {"exceptions": con.execute("SELECT COUNT(*) FROM exceptions").fetchone()[0],
                "bank_rec_unexplained": float(rec)}

    def publish():
        os.makedirs(a.out, exist_ok=True)
        period = con.execute(f"SELECT period_name FROM gl_periods WHERE DATE '{a.as_of}' BETWEEN start_date AND end_date").fetchone()[0]
        frames = {}
        for sheet, table, order in REPORTS:
            q = f"SELECT * FROM {table}"
            if table == "trial_balance":
                q += f" WHERE period_name = '{period}'"
            if order:
                q += f" ORDER BY {order}"
            frames[sheet] = con.execute(q).df()
        xlsx = os.path.join(a.out, f"close_pack_{period}.xlsx")
        with pd.ExcelWriter(xlsx, engine="openpyxl") as xw:
            for sheet, df in frames.items():
                df.to_excel(xw, sheet_name=sheet, index=False)
                ws = xw.sheets[sheet]
                for i, col in enumerate(df.columns, 1):
                    width = max([len(str(col))] + [len(str(v)) for v in df[col].head(200)]) + 2
                    ws.column_dimensions[ws.cell(1, i).column_letter].width = min(width, 60)
        page = os.path.join(a.out, f"close_pack_{period}.html")
        write_html(page, period, a.as_of, frames)
        return {"files": [os.path.basename(xlsx), os.path.basename(page)]}

    try:
        run.step("extract", extract)
        run.step("stage", stage)
        run.step("validate", validate)
        run.step("transform", transform)
        run.step("publish", publish)
    except SystemExit as e:
        if run.steps and run.steps[-1].get("step") != "validate":
            run.log("failed", {"error": str(e)})
        print(e, file=sys.stderr)
        sys.exit(1)
    run.log("success")
    print("Close pack published to", a.out)


def fmt(v):
    if isinstance(v, float) or (hasattr(v, "is_finite") and not isinstance(v, int)):
        try:
            return f"{float(v):,.2f}"
        except (TypeError, ValueError):
            pass
    return html.escape(str(v))


def table_html(df, limit=25):
    head = "".join(f"<th>{html.escape(str(c).replace('_', ' '))}</th>" for c in df.columns)
    rows = "".join("<tr>" + "".join(f"<td>{fmt(v)}</td>" for v in r) + "</tr>"
                   for r in df.head(limit).itertuples(index=False))
    more = f"<p class=note>Showing {limit} of {len(df)} rows; the Excel pack has all of them.</p>" if len(df) > limit else ""
    return f"<table><thead><tr>{head}</tr></thead><tbody>{rows}</tbody></table>{more}"


def write_html(path, period, as_of, frames):
    sections = ["Summary KPIs", "Exceptions", "Bank Reconciliation", "AP to GL Recon", "AR to GL Recon",
                "Income Statement", "Cash Flow", "AP Aging", "AR Aging", "Data Quality"]
    body = "".join(f"<h2>{s}</h2>{table_html(frames[s])}" for s in sections)
    doc = f"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>Close pack {period}</title>
<style>
body{{font-family:-apple-system,Helvetica,Arial,sans-serif;margin:32px;color:#1f2833;max-width:1200px}}
h1{{font-size:22px;margin-bottom:4px}} h2{{font-size:16px;margin-top:28px;border-bottom:1px solid #ccd;padding-bottom:4px}}
table{{border-collapse:collapse;font-size:12px;width:100%}} th,td{{padding:4px 8px;border-bottom:1px solid #eee;text-align:left}}
th{{background:#f3f5f7}} td:not(:first-child){{font-variant-numeric:tabular-nums}} .note{{color:#667;font-size:12px}}
</style></head><body>
<h1>Month-end close pack: {period}</h1>
<p class=note>As of {as_of}. Generated {datetime.now():%Y-%m-%d %H:%M}. Synthetic data shaped like Oracle Fusion GL, AP, AR and Cash Management extracts.</p>
{body}</body></html>"""
    with open(path, "w") as f:
        f.write(doc)


if __name__ == "__main__":
    main()
