# %% [markdown]
# # Procurement & Vendor Performance Analytics — Python / Colab
# **Synthetic dataset (INR). Independent portfolio case study — not Razorpay data.**
#
# This notebook (1) loads the 8 CSVs, (2) cleans & validates them, (3) rebuilds the same join-safe KPI tables as the MySQL views,
# (4) **reconciles to the SQL control totals**, (5) draws the insight charts, and (6) exports Tableau-ready extracts.
#
# **How to run in Google Colab:** Runtime ▸ Run all. When the upload box appears, select all 8 CSV files at once.

# %% [markdown]
# ## 0. Settings — the only things you should edit
# %%
AS_OF = "2026-10-31"        # snapshot date (same value as analysis_config.as_of_date in MySQL)
TOL   = 0.01                # rupee tolerance for reconciliation

# Control totals produced by 04_analysis_queries.sql (Q0). If you re-run SQL and get different numbers, paste yours here.
SQL_CONTROLS = {
    "net_po_spend_inr":       6315098565.73,
    "po_count_excl_cancelled": 3331,
    "approved_invoice_value": 3862914176.83,
    "outstanding_inr":        1536957583.30,
    "overdue_invoice_count":  1866,
    "overdue_inr":            1337540284.40,
    "pending_approval_inr":    925434515.51,
}

# %% [markdown]
# ## 1. Load the CSVs
# %%
import os, glob, warnings
import pandas as pd, numpy as np
import matplotlib.pyplot as plt
warnings.filterwarnings("ignore")
pd.options.display.float_format = "{:,.2f}".format
pd.options.display.width = 200

NAMES = ["vendors","departments","items","purchase_orders","po_lines","invoices","payments","vendor_quality"]
try:                                   # Google Colab
    from google.colab import files
    missing = [n for n in NAMES if not os.path.exists(f"{n}.csv")]
    if missing:
        print("Select ALL 8 CSV files in the dialog:", missing)
        files.upload()
    DATA_DIR = "."
except ImportError:                    # running locally
    DATA_DIR = os.environ.get("DATA_DIR", ".")

raw = {n: pd.read_csv(os.path.join(DATA_DIR, f"{n}.csv")) for n in NAMES}
print({n: raw[n].shape for n in NAMES})

# %% [markdown]
# ## 2. Clean & type the data
# `invoices.csv` stores dates as **dd/mm/yy** (e.g. `17/04/26`) while every other file uses ISO `yyyy-mm-dd`. Parse them explicitly or Python will silently read some as month-first.
# %%
vendors, departments, items = raw["vendors"].copy(), raw["departments"].copy(), raw["items"].copy()
po, pl, inv, pay, vq = (raw[k].copy() for k in ["purchase_orders","po_lines","invoices","payments","vendor_quality"])

for c in ["invoice_date","received_date","approval_date","due_date"]:
    inv[c] = pd.to_datetime(inv[c], format="%d/%m/%y", errors="raise")
for df, cols in [(po,["po_date","expected_delivery_or_service_date","actual_delivery_or_service_date"]),
                 (pay,["payment_date"]), (vq,["event_date"]), (vendors,["onboarding_date"])]:
    for c in cols: df[c] = pd.to_datetime(df[c], errors="raise")
for df in (vendors, items, po, pl, inv, pay, vq):
    df["is_synthetic"] = df["is_synthetic"].astype(str).str.upper().eq("TRUE")
po["delivery_delay_days"] = po["delivery_delay_days"].round().astype("Int64")

as_of = pd.Timestamp(AS_OF)
print("Parsed OK. Invoice dates:", inv.invoice_date.min().date(), "→", inv.invoice_date.max().date())

# %% [markdown]
# ## 3. Data-quality checks (mirrors `02_data_quality_checks.sql`)
# %%
def n(x): return int(x)
dq = []
def add(i, rule, cnt, sev, action): dq.append((i, rule, n(cnt), sev, action))

add("DQ-001","PO vendor orphan",            (~po.vendor_id.isin(vendors.vendor_id)).sum(),"Critical","Pass if 0")
add("DQ-002","PO line → PO orphan",         (~pl.po_id.isin(po.po_id)).sum(),"Critical","Pass if 0")
add("DQ-003","Invoice → PO orphan",         (~inv.po_id.isin(po.po_id)).sum(),"Critical","Pass if 0")
add("DQ-004","Payment → invoice orphan",    (~pay.invoice_id.isin(inv.invoice_id)).sum(),"Critical","Pass if 0")
add("DQ-006","line_amount ≠ qty × price",   ((pl.quantity*pl.unit_price - pl.line_amount).abs()>0.01).sum(),"Critical","Pass if 0")
s = pl.groupby("po_id").line_amount.sum()
add("DQ-007","po_amount ≠ Σ lines",         ((po.set_index("po_id").po_amount - s).abs()>0.01).sum(),"Critical","Pass if 0")
paid_all = pay.groupby("invoice_id").payment_amount.sum()
add("DQ-008","Overpaid invoices",           (inv.set_index("invoice_id").invoice_amount.reindex(paid_all.index) + 0.01 < paid_all).sum(),"Critical","Pass if 0")
add("DQ-011","Invoices dated after snapshot",(inv.invoice_date>as_of).sum(),"Warning","Excluded from snapshot KPIs")
add("DQ-012","Payments dated after snapshot",(pay.payment_date>as_of).sum(),"Warning","Not counted as paid")
add("DQ-013","Pending/Rejected but has approval_date",((inv.invoice_status!="Approved")&inv.approval_date.notna()).sum(),"Warning","invoice_status is canonical")
add("DQ-014","Approved but no approval_date",((inv.invoice_status=="Approved")&inv.approval_date.isna()).sum(),"Warning","Excluded from approval-lag only")
x = po.merge(vendors[["vendor_id","onboarding_date"]], on="vendor_id")
add("DQ-015","PO before vendor onboarding_date",(x.po_date<x.onboarding_date).sum(),"Warning","Open — fix generator / relabel")
add("DQ-017","Invoice on Open PO",inv.merge(po[["po_id","po_status"]],on="po_id").po_status.eq("Open").sum(),"Warning","AP exception")
ps = inv.groupby("po_id").invoice_amount.sum().to_frame("inv").join(po.set_index("po_id").po_amount)
add("DQ-018","PO invoiced above PO value",(ps.inv>ps.po_amount+0.01).sum(),"Warning","AP exception")
i2 = inv.set_index("invoice_id").invoice_amount.reindex(paid_all.index)
add("DQ-019","Approved invoice short-paid",(paid_all < i2-0.01).sum(),"Warning","Residual treated as outstanding")
add("DQ-020","Cancelled POs",(po.po_status=="Cancelled").sum(),"Info","Excluded from spend")
dq_df = pd.DataFrame(dq, columns=["issue_id","rule","row_count","severity","action"])
dq_df

# %% [markdown]
# ## 4. Build join-safe analytic tables (same grain & rules as the SQL views)
# **Rules:** Spend = PO-line value on non-Cancelled POs · Payable invoice = *Approved* & dated ≤ snapshot · Outstanding = invoice − payments ≤ snapshot · Ageing on due date.
# %%
# --- PO grain ---------------------------------------------------------------------------------
lines_by_po = pl.groupby("po_id").agg(line_count=("po_line_id","count"), line_total=("line_amount","sum")).reset_index()
inv_by_po   = inv.groupby("po_id").agg(invoice_count=("invoice_id","count"), invoiced_amount=("invoice_amount","sum")).reset_index()
po_summary = (po.merge(vendors[["vendor_id","vendor_name","vendor_type","risk_tier"]], on="vendor_id")
                .merge(departments, on="department_id").merge(lines_by_po, on="po_id").merge(inv_by_po, on="po_id", how="left"))
po_summary[["invoice_count","invoiced_amount"]] = po_summary[["invoice_count","invoiced_amount"]].fillna(0)
po_summary["po_month"]     = po_summary.po_date.dt.to_period("M").dt.to_timestamp()
po_summary["spend_amount"] = np.where(po_summary.po_status=="Cancelled", 0, po_summary.line_total)
po_summary["delivered_on_time"] = np.where(po_summary.po_status=="Delivered", po_summary.delivery_delay_days.astype("float")<=0, np.nan)

# --- PO-line grain ----------------------------------------------------------------------------
po_line_spend = (pl.merge(po[["po_id","po_date","po_status","vendor_id","department_id"]], on="po_id")
                   .merge(vendors[["vendor_id","vendor_name"]], on="vendor_id")
                   .merge(departments, on="department_id")
                   .merge(items[["item_id","item_name","item_category","unit_of_measure"]], on="item_id"))
po_line_spend["po_month"]     = po_line_spend.po_date.dt.to_period("M").dt.to_timestamp()
po_line_spend["spend_amount"] = np.where(po_line_spend.po_status=="Cancelled", 0, po_line_spend.line_amount)

# --- Invoice grain (payments pre-aggregated first → no fan-out) ------------------------------
pc = pay[pay.payment_status=="Completed"].copy()
pm = pc.groupby("invoice_id").agg(paid_amount_all_dates=("payment_amount","sum"), payment_date=("payment_date","min")).reset_index()
pm2 = pc[pc.payment_date<=as_of].groupby("invoice_id").payment_amount.sum().rename("paid_at_snapshot").reset_index()
po_inv_tot = inv.groupby("po_id").invoice_amount.sum().rename("po_invoiced").reset_index()

ip = (inv.merge(po[["po_id","department_id","po_status","po_amount"]], on="po_id")
         .merge(vendors[["vendor_id","vendor_name"]], on="vendor_id")
         .merge(departments, on="department_id")
         .merge(pm, on="invoice_id", how="left").merge(pm2, on="invoice_id", how="left").merge(po_inv_tot, on="po_id", how="left"))
ip[["paid_amount_all_dates","paid_at_snapshot"]] = ip[["paid_amount_all_dates","paid_at_snapshot"]].fillna(0)
ip[["paid_amount_all_dates","paid_at_snapshot"]] = ip[["paid_amount_all_dates","paid_at_snapshot"]].round(2)
ip["in_snapshot"]         = ip.invoice_date <= as_of
ip["invoice_month"]       = ip.invoice_date.dt.to_period("M").dt.to_timestamp()
ip["outstanding_amount"]  = np.where((ip.invoice_status=="Approved") & ip.in_snapshot, ip.invoice_amount - ip.paid_at_snapshot, 0.0).round(2)
ip["days_past_due_at_snapshot"] = (as_of - ip.due_date).dt.days.clip(lower=0)
ip["days_invoice_to_payment"]   = (ip.payment_date - ip.invoice_date).dt.days
ip["days_paid_vs_due"]          = (ip.payment_date - ip.due_date).dt.days
ip["approval_lag_days"]         = np.where(ip.invoice_status.eq("Approved") & ip.approval_date.notna(), (ip.approval_date-ip.received_date).dt.days, np.nan)
ip["flag_invoice_on_open_po"]   = ip.po_status.eq("Open")
ip["flag_po_overbilled"]        = ip.po_invoiced > ip.po_amount + 0.01
ip["flag_status_date_conflict"] = ip.invoice_status.ne("Approved") & ip.approval_date.notna()
bins, labels = [-1,0,30,60,90,10**6], ["0 Not yet due","1-30","31-60","61-90","90+"]
ip["ageing_bucket"] = np.where(ip.outstanding_amount>0, pd.cut(ip.days_past_due_at_snapshot, bins=bins, labels=labels).astype(str), None)
ip = ip.drop(columns=["po_amount","po_invoiced"])

# --- Vendor scorecard -------------------------------------------------------------------------
g = po_summary.groupby("vendor_id")
vs = pd.DataFrame({
    "spend": g.spend_amount.sum(),
    "po_count": g.apply(lambda d:(d.po_status!="Cancelled").sum()),
    "delivered_pos": g.apply(lambda d:(d.po_status=="Delivered").sum()),
    "on_time_delivery_pct": g.apply(lambda d: 100*d.delivered_on_time.sum()/max((d.po_status=="Delivered").sum(),1)),
    "avg_delay_days": g.delivery_delay_days.apply(lambda s: s.astype("float").mean()),
})
snap = ip[ip.in_snapshot & ip.invoice_status.eq("Approved")]
gi = ip.groupby("vendor_id")
vs["invoice_value"] = snap.groupby("vendor_id").invoice_amount.sum()
vs["outstanding"]   = gi.outstanding_amount.sum()
vs["overdue"]       = ip[(ip.outstanding_amount>0)&(ip.days_past_due_at_snapshot>0)].groupby("vendor_id").outstanding_amount.sum()
vs["avg_days_to_pay"] = gi.days_invoice_to_payment.mean()
vq["sev_pts"] = vq.severity.map({"High":3,"Medium":2,"Low":1})
gq = vq.groupby("vendor_id")
vs["quality_events"]        = gq.size()
vs["high_severity_events"]  = gq.apply(lambda d:(d.severity=="High").sum())
vs["unresolved_events"]     = gq.apply(lambda d:(d.resolution_status!="Resolved").sum())
vs["severity_index"]        = gq.sev_pts.sum()
vs = vendors[["vendor_id","vendor_name","vendor_type","risk_tier"]].merge(vs.reset_index(), on="vendor_id", how="left").fillna({c:0 for c in ["invoice_value","outstanding","overdue","quality_events","high_severity_events","unresolved_events","severity_index"]})
vs["severity_index_per_100_pos"] = vs.severity_index / vs.po_count.replace(0,np.nan) * 100
vs["spend_share"]  = vs.spend / vs.spend.sum()
vs = vs.sort_values("spend", ascending=False).reset_index(drop=True)
for c in ["spend","invoice_value","outstanding","overdue"]: vs[c] = vs[c].round(2)
vs["spend_rank"] = np.arange(1, len(vs)+1)
vs["cumulative_spend_share"] = vs.spend_share.cumsum()

# --- Monthly trend ----------------------------------------------------------------------------
mt = (po_summary.groupby("po_month").agg(po_count=("po_status", lambda s:(s!="Cancelled").sum()), spend=("spend_amount","sum")).reset_index().rename(columns={"po_month":"month_start"})
      .merge(snap.groupby("invoice_month").agg(invoice_count=("invoice_id","count"), invoice_value=("invoice_amount","sum")).reset_index().rename(columns={"invoice_month":"month_start"}), on="month_start", how="left")
      .merge(pc[pc.payment_date<=as_of].assign(month_start=lambda d:d.payment_date.dt.to_period("M").dt.to_timestamp()).groupby("month_start").payment_amount.sum().rename("payment_value").reset_index(), on="month_start", how="left")
      .fillna(0))
for c in ["spend","invoice_value","payment_value"]: mt[c] = mt[c].round(2)

# --- Quality events (event grain) ---------------------------------------------------------------
quality_events = vq.merge(vendors[["vendor_id","vendor_name","vendor_type","risk_tier"]], on="vendor_id").drop(columns=["sev_pts"])
quality_events["is_unresolved"] = quality_events.resolution_status.ne("Resolved")
print("tables built:", {k:v.shape for k,v in dict(po_summary=po_summary, po_line_spend=po_line_spend, invoice_position=ip, vendor_scorecard=vs, monthly=mt, quality=quality_events).items()})

# %% [markdown]
# ## 5. Reconcile Python ⇄ SQL (acceptance test BR-FR-06)
# Every line must say **PASS**. A FAIL means the CSVs, snapshot date or a rule differs between the two tools.
# %%
py = {
  "net_po_spend_inr":        po_summary.spend_amount.sum(),
  "po_count_excl_cancelled": int((po_summary.po_status!="Cancelled").sum()),
  "approved_invoice_value":  ip[ip.in_snapshot & ip.invoice_status.eq("Approved")].invoice_amount.sum(),
  "outstanding_inr":         ip.outstanding_amount.sum(),
  "overdue_invoice_count":   int(((ip.outstanding_amount>0)&(ip.days_past_due_at_snapshot>0)).sum()),
  "overdue_inr":             ip[(ip.outstanding_amount>0)&(ip.days_past_due_at_snapshot>0)].outstanding_amount.sum(),
  "pending_approval_inr":    ip[ip.in_snapshot & ip.invoice_status.eq("Pending")].invoice_amount.sum(),
}
rec = pd.DataFrame({"python":py, "sql":SQL_CONTROLS}); rec["diff"] = rec.python - rec.sql
rec["result"] = np.where(rec["diff"].abs()<=TOL, "PASS", "FAIL")
display(rec) if "display" in globals() else print(rec)
# Internal join-safety checks
checks = {
  "vendor scorecard spend = PO spend":      abs(vs.spend.sum()-po_summary.spend_amount.sum())<=TOL,
  "monthly spend = PO spend":               abs(mt.spend.sum()-po_summary.spend_amount.sum())<=TOL,
  "PO-line spend = PO spend":               abs(po_line_spend.spend_amount.sum()-po_summary.spend_amount.sum())<=TOL,
  "invoice rows preserved (3412)":          len(ip)==3412,
  "PO rows preserved (3600)":               len(po_summary)==3600,
  "ageing buckets sum to outstanding":      abs(ip.groupby("ageing_bucket").outstanding_amount.sum().sum()-ip.outstanding_amount.sum())<=TOL,
}
for k,v in checks.items(): print(("PASS" if v else "FAIL"), "-", k)

# %% [markdown]
# ## 6. Insights (evidence for the Phase 7 register)
# %%
paid = ip[ip.payment_date.notna() & (ip.payment_date<=as_of)]
ins = {
 "Net PO spend (₹ crore)":                      po_summary.spend_amount.sum()/1e7,
 "Cancelled PO value excluded (₹ crore)":       po_summary.loc[po_summary.po_status=="Cancelled","line_total"].sum()/1e7,
 "Top-5 vendor share %":                        100*vs.spend_share.head(5).sum(),
 "Top-10 vendor share %":                       100*vs.spend_share.head(10).sum(),
 "HHI (0–10,000; <1,500 = unconcentrated)":     (vs.spend_share*100).pow(2).sum(),
 "Outstanding payable (₹ crore)":               ip.outstanding_amount.sum()/1e7,
 "…of which 90+ days past due %":               100*ip[ip.ageing_bucket=="90+"].outstanding_amount.sum()/ip.outstanding_amount.sum(),
 "…from approved invoices with NO payment (₹ cr)": ip[(ip.outstanding_amount>0)&(ip.paid_at_snapshot==0)].outstanding_amount.sum()/1e7,
 "…from short-paid residuals (₹ cr)":           ip[(ip.outstanding_amount>0)&(ip.paid_at_snapshot>0)].outstanding_amount.sum()/1e7,
 "Pending-approval invoices (₹ crore)":         ip[ip.in_snapshot&ip.invoice_status.eq("Pending")].invoice_amount.sum()/1e7,
 "Median days invoice→payment":                 paid.days_invoice_to_payment.median(),
 "Paid on/before due date %":                   100*(paid.days_paid_vs_due<=0).mean(),
 "Avg days late when late":                     paid.loc[paid.days_paid_vs_due>0,"days_paid_vs_due"].mean(),
 "Avg payment terms (days, due−invoice)":       (inv.due_date-inv.invoice_date).dt.days.mean(),
 "On-time delivery % (delivered POs)":          100*po_summary.delivered_on_time.dropna().mean(),
 "Quality events unresolved %":                 100*quality_events.is_unresolved.mean(),
 "High-severity share of events %":             100*(quality_events.severity=="High").mean(),
 "Over-billed excess over PO value (₹ crore)":  (ps.inv-ps.po_amount).clip(lower=0).sum()/1e7,
}
pd.Series(ins, name="value").to_frame()

# %%
# Does the vendor risk_tier actually line up with observed quality events / delivery?
tier = vs.groupby("risk_tier").agg(vendors=("vendor_id","count"), events=("quality_events","sum"),
                                   avg_severity_index=("severity_index","mean"), avg_on_time_pct=("on_time_delivery_pct","mean"))
tier = tier.reindex(["Low","Medium","High"]); tier

# %% [markdown]
# ## 7. Charts
# %%
fig, ax = plt.subplots(2, 2, figsize=(15, 9))
# a) monthly spend
ax[0,0].plot(mt.month_start, mt.spend/1e7, marker="o", ms=3); ax[0,0].set_title("Monthly net PO spend (₹ crore)"); ax[0,0].grid(alpha=.3)
# b) ageing
ag = ip[ip.outstanding_amount>0].groupby("ageing_bucket").outstanding_amount.sum().reindex(labels)/1e7
ax[0,1].bar(ag.index, ag.values, color=["#9ecae1","#fdd49e","#fdae6b","#f16913","#a63603"]); ax[0,1].set_title(f"Outstanding by ageing bucket (₹ crore) — as of {AS_OF}")
# c) vendor pareto
top = vs.head(20); ax[1,0].bar(top.vendor_name.str.replace("Simulated Vendor ","V"), 100*top.spend_share); ax[1,0].set_title("Top-20 vendor spend share %"); ax[1,0].tick_params(axis="x", rotation=90)
a2 = ax[1,0].twinx(); a2.plot(range(len(top)), 100*top.cumulative_spend_share, color="k", marker=".", lw=1); a2.set_ylabel("cumulative %")
# d) delivery vs quality scatter
sc = ax[1,1].scatter(vs.on_time_delivery_pct, vs.severity_index, s=vs.spend/2e6, c=vs.risk_tier.map({"Low":"#2ca02c","Medium":"#ff7f0e","High":"#d62728"}), alpha=.6)
ax[1,1].set_xlabel("On-time delivery % (delivered POs)"); ax[1,1].set_ylabel("Quality severity index"); ax[1,1].set_title("Vendors: delivery vs quality (bubble = spend, colour = risk tier)")
plt.tight_layout(); plt.show()

# %% [markdown]
# ## 8. Export Tableau-ready extracts
# One flat table per grain; pre-aggregated and join-safe. Download the zip, then upload the CSVs to Tableau Cloud.
# %%
OUT = "tableau_extracts"; os.makedirs(OUT, exist_ok=True)
def save(df, name): df.to_csv(f"{OUT}/{name}.csv", index=False, date_format="%Y-%m-%d"); print(f"{name}.csv  {df.shape}")
save(po_summary.drop(columns=["currency","is_synthetic"]),            "fact_po")
save(po_line_spend,                                                    "fact_po_line")
save(ip.drop(columns=["is_synthetic"]),                                "fact_invoice")
save(vs,                                                               "dim_vendor_scorecard")
save(mt,                                                               "monthly_trend")
save(quality_events.drop(columns=["is_synthetic"]),                    "fact_quality_event")
save(dq_df,                                                            "dq_exception_summary")
pd.DataFrame({"as_of_date":[AS_OF]}).to_csv(f"{OUT}/snapshot_date.csv", index=False)
import shutil; shutil.make_archive("tableau_extracts", "zip", OUT)
try: files.download("tableau_extracts.zip")
except Exception: print("Zip saved as tableau_extracts.zip")
