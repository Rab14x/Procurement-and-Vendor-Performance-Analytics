-- =====================================================================
-- 04_analysis_queries.sql  |  Phase 5 queries rewritten for the ACTUAL schema
-- Q-IDs map to the Phase 5 / Insight register (INS-01..INS-04).  Run 03 first.
-- =====================================================================
USE procurement_analytics;

-- Q0  Headline KPI row (Executive Overview cards) ------------------------
SELECT (SELECT SUM(spend_amount) FROM vw_po_summary)                                   AS net_po_spend_inr,
       (SELECT COUNT(*) FROM vw_po_summary WHERE po_status <> 'Cancelled')            AS po_count_excl_cancelled,
       (SELECT SUM(invoice_amount) FROM vw_invoice_position WHERE in_snapshot AND invoice_status='Approved') AS approved_invoice_value,
       (SELECT SUM(outstanding_amount) FROM vw_invoice_position)                      AS outstanding_inr,
       (SELECT COUNT(*) FROM invoice_outstanding_view WHERE days_past_due_at_snapshot > 0) AS overdue_invoice_count,
       (SELECT SUM(outstanding_amount) FROM invoice_outstanding_view WHERE days_past_due_at_snapshot > 0) AS overdue_inr,
       (SELECT SUM(invoice_amount) FROM vw_invoice_position WHERE in_snapshot AND invoice_status='Pending') AS pending_approval_inr,
       (SELECT COUNT(*) FROM vendors)                                                 AS vendor_count;

-- Q1  PO count and spend by month (BR-01 / BR-08) ----------------------
SELECT month_start, po_count, spend FROM vw_monthly_trend ORDER BY month_start;

-- Q1b Spend by PO status - shows why Cancelled must be excluded ----------
SELECT po_status, COUNT(*) po_count, SUM(po_amount) po_value,
       ROUND(100*SUM(po_amount)/SUM(SUM(po_amount)) OVER (),1) AS pct_of_total
FROM purchase_orders GROUP BY po_status;

-- Q2  Department spend (pre-aggregated lines) -------------------------
SELECT department_name, SUM(spend_amount) AS spend,
       ROUND(100*SUM(spend_amount)/SUM(SUM(spend_amount)) OVER (),1) AS share_pct
FROM vw_po_line_spend GROUP BY department_name ORDER BY spend DESC;

-- Q2b Category spend ------------------------------------------------
SELECT item_category, SUM(spend_amount) AS spend,
       ROUND(100*SUM(spend_amount)/SUM(SUM(spend_amount)) OVER (),1) AS share_pct
FROM vw_po_line_spend GROUP BY item_category ORDER BY spend DESC;

-- Q3  Vendor spend, share, cumulative share, concentration (INS-01) ---------
SELECT vendor_name, vendor_type, risk_tier, spend, ROUND(100*spend_share,2) AS share_pct,
       ROUND(100*cumulative_spend_share,1) AS cum_share_pct, spend_rank
FROM vw_vendor_scorecard ORDER BY spend_rank LIMIT 15;

-- Q3b Concentration summary: top-5 / top-10 share and HHI (0-10,000) -------
SELECT ROUND(100*SUM(CASE WHEN spend_rank<=5  THEN spend_share END),1) AS top5_share_pct,
       ROUND(100*SUM(CASE WHEN spend_rank<=10 THEN spend_share END),1) AS top10_share_pct,
       ROUND(SUM(POW(spend_share*100,2)),0)                            AS hhi
FROM vw_vendor_scorecard;

-- Q4  Invoice status distribution ------------------------------------
SELECT invoice_status, COUNT(*) AS invoice_count, SUM(invoice_amount) AS invoice_value
FROM vw_invoice_position WHERE in_snapshot GROUP BY invoice_status;

-- Q5  Payments aggregated by invoice (join-safe building block) ----------
-- NB: Phase 5 template used payment_status='captured'. In this data the only status is 'Completed'.
SELECT invoice_id, SUM(payment_amount) AS paid_amount, MAX(payment_date) AS latest_payment_date
FROM payments WHERE payment_status = 'Completed' GROUP BY invoice_id LIMIT 20;

-- Q6  Outstanding by invoice (top 20 balances) ------------------------
SELECT invoice_id, vendor_name, invoice_amount, paid_at_snapshot, outstanding_amount, due_date
FROM vw_invoice_position WHERE outstanding_amount > 0 ORDER BY outstanding_amount DESC LIMIT 20;

-- Q7  Overdue list, oldest first (INS-02) -----------------------------
SELECT invoice_id, vendor_id, vendor_name, due_date, days_past_due_at_snapshot, invoice_amount, outstanding_amount
FROM invoice_outstanding_view WHERE days_past_due_at_snapshot > 0
ORDER BY days_past_due_at_snapshot DESC LIMIT 50;

-- Q8  Ageing buckets (exhaustive: includes 'Not yet due') ------------------
SELECT ageing_bucket, COUNT(*) AS invoice_count, SUM(outstanding_amount) AS outstanding_value,
       ROUND(100*SUM(outstanding_amount)/SUM(SUM(outstanding_amount)) OVER (),1) AS pct
FROM invoice_outstanding_view GROUP BY ageing_bucket ORDER BY ageing_bucket;

-- Q9  Payment cycle: invoice -> payment (INS-03) --------------------------
SELECT COUNT(*) paid_invoices, ROUND(AVG(days_invoice_to_payment),1) AS avg_days,
       MIN(days_invoice_to_payment) min_days, MAX(days_invoice_to_payment) max_days
FROM vw_invoice_position WHERE payment_date IS NOT NULL AND payment_date <= (SELECT as_of_date FROM analysis_config);

-- Q9b On-time payment rate (paid on/before due date) ------------------
SELECT COUNT(*) paid_invoices, SUM(days_paid_vs_due <= 0) paid_on_time,
       ROUND(100*SUM(days_paid_vs_due <= 0)/COUNT(*),1) AS on_time_pct,
       ROUND(AVG(CASE WHEN days_paid_vs_due > 0 THEN days_paid_vs_due END),1) AS avg_days_late_when_late
FROM vw_invoice_position WHERE payment_date IS NOT NULL AND payment_date <= (SELECT as_of_date FROM analysis_config);

-- Q9c Median days to pay (MySQL 8 has no MEDIAN; use window functions) ------
SELECT ROUND(AVG(days_invoice_to_payment),1) AS median_days_to_pay FROM (
  SELECT days_invoice_to_payment,
         ROW_NUMBER() OVER (ORDER BY days_invoice_to_payment) rn, COUNT(*) OVER () cnt
  FROM vw_invoice_position WHERE payment_date IS NOT NULL AND payment_date <= (SELECT as_of_date FROM analysis_config)
) t WHERE rn IN (FLOOR((cnt+1)/2), CEIL((cnt+1)/2));

-- Q10 Vendor quality roll-up (INS-04) -- events, not scores -----------------
SELECT vendor_name, risk_tier, quality_events, high_severity_events, unresolved_events,
       severity_index, ROUND(severity_index_per_100_pos,1) AS sev_idx_per_100_pos, spend
FROM vw_vendor_scorecard ORDER BY severity_index DESC LIMIT 15;

-- Q10b Quality events by type x severity ---------------------------------
SELECT event_type, SUM(severity='High') high_cnt, SUM(severity='Medium') med_cnt, SUM(severity='Low') low_cnt,
       COUNT(*) total, SUM(resolution_status<>'Resolved') unresolved
FROM vendor_quality GROUP BY event_type ORDER BY total DESC;

-- Q11 Delivery performance by vendor ----------------------------------
SELECT vendor_name, delivered_pos, ROUND(on_time_delivery_pct,1) on_time_pct, ROUND(avg_delay_days,1) avg_delay_days
FROM vw_vendor_scorecard ORDER BY on_time_delivery_pct;

-- Q12 Exceptions register (feeds Dashboard 05) ----------------------------
SELECT 'Invoice on Open (undelivered) PO' AS exception, COUNT(*) cnt, SUM(invoice_amount) value_inr
  FROM vw_invoice_position WHERE flag_invoice_on_open_po AND in_snapshot UNION ALL
SELECT 'PO invoiced above PO value', COUNT(*), SUM(invoice_amount)
  FROM vw_invoice_position WHERE flag_po_overbilled AND in_snapshot UNION ALL
SELECT 'Invoice 90+ days overdue', COUNT(*), SUM(outstanding_amount)
  FROM invoice_outstanding_view WHERE ageing_bucket='90+' UNION ALL
SELECT 'Status/approval-date conflict', COUNT(*), SUM(invoice_amount)
  FROM vw_invoice_position WHERE flag_status_date_conflict AND in_snapshot;

-- Q13 RECONCILIATION (must all be 0) --------------------------------------
SELECT 'Spend: view vs lines (non-cancelled)' AS control,
       (SELECT SUM(spend_amount) FROM vw_po_summary) - (SELECT SUM(l.line_amount) FROM po_lines l JOIN purchase_orders p USING(po_id) WHERE p.po_status<>'Cancelled') AS diff UNION ALL
SELECT 'Spend: vendor scorecard vs PO view',
       (SELECT SUM(spend) FROM vw_vendor_scorecard) - (SELECT SUM(spend_amount) FROM vw_po_summary) UNION ALL
SELECT 'Spend: monthly trend vs PO view',
       (SELECT SUM(spend) FROM vw_monthly_trend) - (SELECT SUM(spend_amount) FROM vw_po_summary) UNION ALL
SELECT 'Spend: department vs category',
       (SELECT SUM(spend_amount) FROM vw_po_line_spend) - (SELECT SUM(spend_amount) FROM vw_po_summary) UNION ALL
SELECT 'Outstanding: scorecard vs invoice view',
       (SELECT SUM(outstanding) FROM vw_vendor_scorecard) - (SELECT SUM(outstanding_amount) FROM vw_invoice_position) UNION ALL
SELECT 'Invoice row count preserved (3412)', (SELECT COUNT(*) FROM vw_invoice_position) - 3412 UNION ALL
SELECT 'PO row count preserved (3600)',      (SELECT COUNT(*) FROM vw_po_summary) - 3600;
