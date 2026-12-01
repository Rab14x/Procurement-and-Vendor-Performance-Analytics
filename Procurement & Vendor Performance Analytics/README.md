# Procurement & Vendor Performance Analytics

An independent portfolio case study: from purchase orders to a reconciled dashboard, using **SQL (MySQL / MariaDB), Python (Google Colab) and Tableau Public**.

> **About the data.** Every record here is fabricated. Razorpay does not publish its confidential data, so I referenced the public description of the RazorpayX Source to Pay workflow (purchase order, invoice, approval, payment) and generated my own values. This is **not Razorpay data**, and Razorpay has not reviewed or endorsed it. Nothing here is a claim about any real company or vendor.

![Dashboard](images/dashboard.png)

**Live dashboard:** [Tableau Public link - add here]

## What I built

- 8 CSV tables, 16,735 rows, INR, PO dates Jan 2024 to Oct 2026, one fixed snapshot date (31 Oct 2026)
- 21 data quality checks logged to a table, nothing deleted
- Join-safe SQL views (one grain each) and queries Q0 to Q13
- An independent Python rebuild that reconciles to SQL: 7 control totals and 6 join-safety checks, all PASS
- One Tableau dashboard: four KPI cards and six charts
- BRD and master FRD (PDF), a phase-wise FRD, eight phase documents, a 28-page report and a 14-slide deck
- An Excel data profiling workbook and the Tableau workbook (.twb)

## Headline results (on the fabricated data)

| Measure | Result |
|---|---|
| Net PO spend | Rs 631.5 Cr (cancelled POs excluded) |
| Outstanding payable | Rs 153.7 Cr |
| Overdue invoices | 1,866 |
| Pending approval | Rs 92.54 Cr |
| 90+ days past due | Rs 123.0 Cr (80% of outstanding) |
| Vendor concentration | Top 5 = 12.6%, HHI 204 |

The 90+ share comes from how the data was generated: every payment is 50, 75, 90 or 100 percent of its invoice, so part-paid balances never clear.

## KPI rules

- **Spend** = PO line value on POs that are not cancelled
- **Outstanding** = approved invoice amount minus payments dated on or before the snapshot
- **Overdue** = outstanding above zero and due date before the snapshot
- **Snapshot date** = 2026-10-31, stored once in `analysis_config`; nothing uses today's date

## Repository layout

```
data/               the 8 source CSVs (fabricated)
excel/              Excel data profiling workbook
sql/                01 schema + load, 02 quality checks, 03 KPI views, 04 analysis queries
sql/backup/         full database dump (MariaDB) to restore without re-running the load
python/             Colab notebook (executed) and the same pipeline as a script
tableau/extracts/   8 extracts, one grain each
tableau/workbook/   Tableau workbook (.twb); point it at ../extracts when Tableau asks
docs/requirements/  BRD, master FRD, phase-wise FRD
docs/phases/        Phase 1 to 8 documents
docs/report/        28-page project report (PDF and Word)
docs/presentation/  14-slide deck
images/             dashboard screenshot, ERD, pipeline diagram
```

## How to reproduce

1. Put the CSVs in one folder and set that folder path in `sql/01_schema_and_load.sql` (replace `YOUR_NAME`). `local_infile` must be enabled.
2. Run `sql/01` to `sql/04` in order. Query Q13 should show 0.00 on every row.
3. Open `python/Procurement_Vendor_Analytics_Colab.ipynb` in Google Colab, run all, and upload the same 8 CSVs. Expect 7 PASS and 6 PASS.
4. Open Tableau and connect each sheet to one file in `tableau/extracts/`.

## Reading order

1. `docs/report/Project_Report.pdf`
2. `docs/requirements/` BRD, then the FRD
3. `docs/phases/` Phase 1 to 8

## Tools

MariaDB 10.11 / MySQL 8, Python (pandas) in Google Colab, Tableau Public.

## Status

Dashboard published. Remaining before I call it final: test the Tableau link signed out, and re-check the Razorpay product wording.
