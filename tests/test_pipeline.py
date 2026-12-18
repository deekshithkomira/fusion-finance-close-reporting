"""
End-to-end test: generate fresh data, run the pipeline, and check that
  - every planted issue is reported, and nothing else is
  - the bank reconciliation and both subledger reconciliations fully explain their differences
  - the trial balance balances
Run with:  python -m pytest -q
"""
import json
import os
import subprocess
import sys
from collections import Counter

import duckdb
import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


@pytest.fixture(scope="module", params=[7, 42, 2026, 99])
def warehouse(request, tmp_path_factory):
    tmp = tmp_path_factory.mktemp(f"seed{request.param}")
    raw, out, db = tmp / "raw", tmp / "out", tmp / "wh.duckdb"
    subprocess.run([sys.executable, "generate_data.py", "--out", raw, "--seed", str(request.param)], cwd=ROOT, check=True)
    subprocess.run([sys.executable, "run_pipeline.py", "--as-of", "2026-06-30", "--raw", raw, "--out", out,
                    "--db", db], cwd=ROOT, check=True)
    planted = json.load(open(raw / "planted_issues.json"))
    return duckdb.connect(str(db), read_only=True), planted, out


def test_every_planted_issue_found_and_nothing_else(warehouse):
    con, planted, _ = warehouse
    expected = Counter()
    for p in planted:
        expected[p["id"]] += len(p["invoice_ids"]) if p["id"] == "AP_NOT_TRANSFERRED_TO_GL" else 1
    found = Counter(r[0] for r in con.execute("SELECT exception_id FROM exceptions").fetchall())
    assert found == expected


def test_bank_rec_fully_explained(warehouse):
    con, planted, _ = warehouse
    assert con.execute("SELECT unreconciled_difference FROM bank_rec").fetchone()[0] == 0
    fee = next(p for p in planted if p["id"] == "CASH_UNRECORDED_BANK_FEE")
    assert float(con.execute("SELECT bank_items_not_in_gl FROM bank_rec").fetchone()[0]) == -float(fee["amount"])


def test_ap_difference_equals_unaccounted_invoices(warehouse):
    con, planted, _ = warehouse
    diff, unexplained = con.execute("SELECT difference, unexplained_difference FROM ap_gl_recon").fetchone()
    p = next(p for p in planted if p["id"] == "AP_NOT_TRANSFERRED_TO_GL")
    assert float(diff) == float(p["amount"]) and unexplained == 0


def test_ar_ties_to_gl(warehouse):
    con, _, _ = warehouse
    assert all(d == 0 for (d,) in con.execute("SELECT difference FROM ar_gl_recon").fetchall())


def test_trial_balance_balances_every_period(warehouse):
    con, _, _ = warehouse
    rows = con.execute("SELECT period_name, SUM(period_dr) - SUM(period_cr), SUM(ending_balance) "
                       "FROM trial_balance GROUP BY 1").fetchall()
    assert all(a == 0 and b == 0 for _, a, b in rows)


def test_close_pack_written(warehouse):
    _, _, out = warehouse
    assert (out / "close_pack_Jun-26.xlsx").exists() and (out / "close_pack_Jun-26.html").exists()
