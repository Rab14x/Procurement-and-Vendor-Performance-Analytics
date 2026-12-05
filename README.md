[README.md](https://github.com/user-attachments/files/35902945/README.md)
# Procurement & Vendor Performance Analytics

![SQL](https://img.shields.io/badge/SQL-MariaDB%20%2F%20MySQL-003545) ![Python](https://img.shields.io/badge/Python-pandas-3776AB) ![Tableau](https://img.shields.io/badge/Tableau-Public-E97627) ![Data](https://img.shields.io/badge/Data-fabricated%20(INR)-5C7C89)

An independent portfolio case study that follows a company's money from **purchase order to invoice to payment**, and shows where spend, cash and vendor performance go wrong. Built with **SQL (MariaDB / MySQL), Python (pandas, Google Colab) and Tableau Public**.

> **About the data.** Every record is fabricated. Razorpay does not publish its confidential data, so I referenced the public description of the RazorpayX Source to Pay workflow (purchase order, invoice, approval, payment) and generated my own values. This is **not Razorpay data**, and Razorpay has not reviewed or endorsed it. Nothing here is a claim about any real company or vendor.

## Live dashboard

**[Open the Tableau Public dashboard](https://public.tableau.com/views/ProcurementVendorAnalysis/ExecutiveOverview)**

![Procurement Vendor Analysis dashboard](images/Dashboard%20Fine%20Tuned.JPG)

## The business questions

1. How much are we spending, and where (department, category, vendor)?
2. How much do we still owe, and how late is it?
3. How much is waiting for approval, and is it holding up payment?
4. Are we dependent on a few vendors?
5. Do vendors deliver on time and at the quality we paid for?
6. Can I trust the numbers? Every figure is reconciled between SQL and Python.

## Headline results (on the fabricated data)

| Measure | Result |
|---|---|
| Net PO spend | Rs 631.5 Cr across 3,331 of 3,600 POs (cancelled POs, Rs 56.1 Cr, excluded) |
| Outstanding payable | Rs 153.7 Cr over 1,998 invoices |
| Overdue invoices | 1,866 (Rs 133.8 Cr) |
| Pending approval | Rs 92.54 Cr over 639 invoices |
| 90+ days past due | Rs 123.0 Cr, 80% of outstanding |
| Vendor concentration | Top 5 vendors 12.6%, top 10 vendors 23.9%, HHI 204 across 50 vendors |
| Invoice-to-payment time | 51.5 days on average (median 51) |
| On-time delivery (strict) | 39.7% |
| Quality events | 500 logged (156 High, 178 Medium, 166 Low); 70% unresolved |

### What the data shows

- **Spend is spread out, not concentrated.** The top 10 of 50 vendors hold under a quarter of spend (HHI 204), so vendor dependency is low. Technology & SaaS (Rs 191.9 Cr) and Professional Services (Rs 161.5 Cr) are the two largest categories.
- **Almost all of the unpaid balance is old.** Of Rs 153.7 Cr outstanding, Rs 123.0 Cr is more than 90 days past due.

  | Ageing bucket | Not yet due | 1-30 | 31-60 | 61-90 | 90+ |
  |---|---|---|---|---|---|
  | Outstanding (Rs Cr) | 19.9 | 5.0 | 3.8 | 1.9 | 123.0 |

  This comes from how the data was generated: every payment is 50, 75, 90 or 100 percent of its invoice, so part-paid balances never clear. I call this out because it is a property of the data, not a finding about a real business.
- **Payments are slow even when approved.** Invoice-to-payment averages 51.5 days against average terms of 44.6 days, and only 30.5% of paid invoices were paid on or before the due date.
- **Quality issues pile up.** 70% of 500 quality events are unresolved, and 156 are High severity.
- **The records themselves have problems.** The data quality checks flag 528 invoices raised against Open POs (Rs 82.2 Cr), 497 overbilled invoices (Rs 98.8 Cr) and 739 invoices whose status conflicts with their approval.

## How it works

![Pipeline](images/pipeline.png)

- **Join-safe SQL.** One grain per view, with payments summed per invoice *before* joining, so totals are never inflated by join fan-out.
- **SQL = Python.** A separate Python rebuild reconciles to the SQL views on **7 control totals and 6 join-safety checks**, all PASS.
- **Data quality is logged, not fixed silently.** 21 checks write to a table. Nothing is deleted or altered.
- **One fixed snapshot date** (31 Oct 2026), stored once in `analysis_config`. Nothing uses today's date, so results never drift.
- **One Tableau extract per chart**, each at a single grain.

### KPI rules

| KPI | Definition |
|---|---|
| Spend | PO line value on POs that are not cancelled |
| Payable | Approved invoice dated on or before the snapshot |
| Outstanding | Approved invoice amount minus payments dated on or before the snapshot |
| Overdue | Outstanding above zero and due date before the snapshot |
| Ageing buckets | Not yet due, 1-30, 31-60, 61-90, 90+ days past due |
| Quality severity index | High = 3, Medium = 2, Low = 1 |
| Vendor concentration | Herfindahl-Hirschman Index (HHI) on vendor share of spend |

### Data model

![ERD](images/erd.png)

8 tables: departments, items, vendors, purchase orders, PO lines, invoices, payments and vendor quality events (16,735 rows, INR, PO dates Jan 2024 to Oct 2026).

## Repository layout

| Folder | What is in it |
|---|---|
| [`data/`](data) | The 8 source CSVs (fabricated) |
| [`excel/`](excel) | Excel data profiling workbook |
| [`sql/`](sql) | `01` schema and load, `02` data quality checks, `03` KPI views, `04` analysis queries; `backup/` holds a full MariaDB dump |
| [`python/`](python) | Executed Colab notebook and the same pipeline as a script |
| [`tableau/`](tableau) | 8 extracts (one grain each) and the workbook (`.twb`) |
| [`docs/requirements/`](docs/requirements) | BRD, master FRD and phase-wise FRD |
| [`docs/phases/`](docs/phases) | Phase 1 to 8 documents |
| [`docs/report/`](docs/report) | 28-page project report (PDF and Word) |
| [`docs/presentation/`](docs/presentation) | 14-slide deck |
| [`images/`](images) | Dashboard screenshot, ERD, pipeline diagram |

## Start here

1. [Project report (PDF)](docs/report/Project%20Report.pdf), the full story in 28 pages
2. [Business Requirements Document](docs/requirements/BRD%20Business%20Requirements%20Document.pdf), then the [Master FRD](docs/requirements/FRD%20Master%20Functional%20Requirements%20Document.pdf)
3. [Presentation deck](docs/presentation/Project%20Deck.pptx), the 14-slide summary
4. [`sql/03_kpi_views.sql`](sql/03_kpi_views.sql), where the KPI logic lives

## How to reproduce

1. Put the CSVs in one folder and set that folder path in `sql/01_schema_and_load.sql` (replace `YOUR_NAME`). `local_infile` must be enabled.
2. Run `sql/01` to `sql/04` in order. Query Q13 should show 0.00 on every row.
3. Open `python/Procurement_Vendor_Analytics_Colab.ipynb` in Google Colab, run all, and upload the same 8 CSVs. Expect 7 PASS and 6 PASS.
4. Open Tableau and connect each sheet to one file in `tableau/extracts/`. If the workbook asks for a data location, point it to `../extracts`.

## Skills demonstrated

Business requirements and functional specification writing, SQL (schema design, views, window logic, data quality checks), Python (pandas) for independent reconciliation, KPI definition, Tableau dashboard design, data storytelling, and documentation.

## Limitations

- The data is fabricated, so the numbers show the method, not the performance of any real company.
- The 90+ day concentration is partly an artefact of the 50/75/90/100 percent payment pattern used to generate the data.
- Tools: MariaDB 10.11 / MySQL 8, Python (pandas) in Google Colab, Tableau Public.

## About me

**Rajit Kanungo**, B.Tech in Information Technology, moving into Business Analyst roles in technology and financial services.

[LinkedIn](https://www.linkedin.com/in/rajit-kanungo) | kanungo.rajit@gmail.com
