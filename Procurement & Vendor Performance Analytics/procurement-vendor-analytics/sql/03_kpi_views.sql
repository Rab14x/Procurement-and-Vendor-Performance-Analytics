-- =====================================================================
-- 03_kpi_views.sql  |  Pre-aggregated, join-safe views (one row per grain)
-- Every view states its GRAIN. Tableau/Python read from these, so all three tools agree.
-- Requires analysis_config (created in 02). Snapshot date = analysis_config.as_of_date.
--
-- KPI RULES (decided on this dataset - see README "Decisions"):
--   Spend            = SUM(po_lines.line_amount) on POs where po_status <> 'Cancelled'
--   Payable invoice  = invoice_status = 'Approved' AND invoice_date <= snapshot
--   Paid at snapshot = payments with payment_date <= snapshot (all are status 'Completed')
--   Outstanding      = Approved invoice_amount - paid at snapshot
--   Overdue          = Outstanding > 0 AND due_date < snapshot ; ageing basis = due date
-- =====================================================================
USE procurement_analytics;

-- ---------- V1. GRAIN: 1 row per PO ----------
CREATE OR REPLACE VIEW vw_po_summary AS
SELECT p.po_id, p.vendor_id, v.vendor_name, v.vendor_type, v.risk_tier,
       p.department_id, d.department_name,
       p.po_date, DATE_FORMAT(p.po_date,'%Y-%m-01') AS po_month,
       QUARTER(p.po_date) AS po_quarter, YEAR(p.po_date) AS po_year,
       p.po_status,
       l.line_count, l.line_total,
       p.po_amount,
       CASE WHEN p.po_status = 'Cancelled' THEN 0 ELSE l.line_total END AS spend_amount,
       p.expected_delivery_or_service_date AS expected_date,
       p.actual_delivery_or_service_date   AS actual_date,
       p.delivery_delay_days,
       CASE WHEN p.po_status = 'Delivered' THEN (p.delivery_delay_days <= 0) END AS delivered_on_time,
       COALESCE(i.invoice_count,0) AS invoice_count,
       COALESCE(i.invoiced_amount,0) AS invoiced_amount
FROM purchase_orders p
JOIN vendors v      ON v.vendor_id = p.vendor_id
JOIN departments d  ON d.department_id = p.department_id
JOIN (SELECT po_id, COUNT(*) line_count, SUM(line_amount) line_total FROM po_lines GROUP BY po_id) l ON l.po_id = p.po_id
LEFT JOIN (SELECT po_id, COUNT(*) invoice_count, SUM(invoice_amount) invoiced_amount FROM invoices GROUP BY po_id) i ON i.po_id = p.po_id;

-- ---------- V2. GRAIN: 1 row per PO line (item / category spend) ----------
CREATE OR REPLACE VIEW vw_po_line_spend AS
SELECT l.po_line_id, l.po_id, p.po_date, DATE_FORMAT(p.po_date,'%Y-%m-01') AS po_month,
       p.po_status, p.vendor_id, v.vendor_name, p.department_id, d.department_name,
       l.item_id, it.item_name, it.item_category, it.unit_of_measure,
       l.quantity, l.unit_price, l.line_amount,
       CASE WHEN p.po_status = 'Cancelled' THEN 0 ELSE l.line_amount END AS spend_amount
FROM po_lines l
JOIN purchase_orders p ON p.po_id = l.po_id
JOIN vendors v         ON v.vendor_id = p.vendor_id
JOIN departments d     ON d.department_id = p.department_id
JOIN items it          ON it.item_id = l.item_id;

-- ---------- V3. GRAIN: 1 row per invoice (the AP position at the snapshot) ----------
-- Payments are pre-aggregated to invoice grain BEFORE joining (no fan-out).
CREATE OR REPLACE VIEW vw_invoice_position AS
SELECT i.invoice_id, i.po_id, i.vendor_id, v.vendor_name, p.department_id, d.department_name,
       p.po_status,
       i.invoice_date, i.received_date, i.approval_date, i.due_date,
       DATE_FORMAT(i.invoice_date,'%Y-%m-01') AS invoice_month,
       i.invoice_status, i.invoice_amount,
       (i.invoice_date <= c.as_of_date) AS in_snapshot,
       COALESCE(pm.paid_amount,0)        AS paid_amount_all_dates,
       COALESCE(pm.paid_at_snapshot,0)   AS paid_at_snapshot,
       pm.first_payment_date             AS payment_date,
       -- outstanding payable balance at snapshot
       CASE WHEN i.invoice_status = 'Approved' AND i.invoice_date <= c.as_of_date
            THEN i.invoice_amount - COALESCE(pm.paid_at_snapshot,0)
            ELSE 0 END AS outstanding_amount,
       -- days past due (0 if not yet due)
       GREATEST(DATEDIFF(c.as_of_date, i.due_date), 0) AS days_past_due_at_snapshot,
       -- cycle metrics (only where a payment exists)
       DATEDIFF(pm.first_payment_date, i.invoice_date) AS days_invoice_to_payment,
       DATEDIFF(pm.first_payment_date, i.due_date)     AS days_paid_vs_due,        -- >0 = paid late
       CASE WHEN i.invoice_status='Approved' AND i.approval_date IS NOT NULL
            THEN DATEDIFF(i.approval_date, i.received_date) END AS approval_lag_days,
       -- exception flags
       (p.po_status = 'Open')                                   AS flag_invoice_on_open_po,
       (po_tot.invoiced > p.po_amount + 0.01)                   AS flag_po_overbilled,
       (i.invoice_status <> 'Approved' AND i.approval_date IS NOT NULL) AS flag_status_date_conflict
FROM invoices i
CROSS JOIN analysis_config c
JOIN purchase_orders p ON p.po_id = i.po_id
JOIN vendors v         ON v.vendor_id = i.vendor_id
JOIN departments d     ON d.department_id = p.department_id
LEFT JOIN (SELECT y.invoice_id, SUM(y.payment_amount) paid_amount, MIN(y.payment_date) first_payment_date,
                  SUM(CASE WHEN y.payment_date <= cc.as_of_date THEN y.payment_amount ELSE 0 END) paid_at_snapshot
           FROM payments y CROSS JOIN analysis_config cc
           WHERE y.payment_status = 'Completed' GROUP BY y.invoice_id) pm ON pm.invoice_id = i.invoice_id
LEFT JOIN (SELECT po_id, SUM(invoice_amount) invoiced FROM invoices GROUP BY po_id) po_tot ON po_tot.po_id = i.po_id;

-- Overdue / ageing view (what Phase 5 called invoice_outstanding_view). GRAIN: 1 row per invoice with balance.
CREATE OR REPLACE VIEW invoice_outstanding_view AS
SELECT ip.*,
       CASE WHEN ip.days_past_due_at_snapshot = 0 THEN '0 Not yet due'
            WHEN ip.days_past_due_at_snapshot <= 30 THEN '1-30'
            WHEN ip.days_past_due_at_snapshot <= 60 THEN '31-60'
            WHEN ip.days_past_due_at_snapshot <= 90 THEN '61-90'
            ELSE '90+' END AS ageing_bucket
FROM vw_invoice_position ip
WHERE ip.outstanding_amount > 0;

-- ---------- V4. GRAIN: 1 row per vendor (scorecard) ----------
CREATE OR REPLACE VIEW vw_vendor_scorecard AS
SELECT x.*,
       RANK() OVER (ORDER BY x.spend DESC)                                    AS spend_rank,
       x.spend / SUM(x.spend) OVER ()                                         AS spend_share,
       SUM(x.spend) OVER (ORDER BY x.spend DESC, x.vendor_id)
         / SUM(x.spend) OVER ()                                               AS cumulative_spend_share
FROM (
  SELECT v.vendor_id, v.vendor_name, v.vendor_type, v.risk_tier,
         COALESCE(po.spend,0)           AS spend,
         COALESCE(po.po_count,0)        AS po_count,
         COALESCE(po.delivered_pos,0)   AS delivered_pos,
         po.on_time_delivery_pct,
         po.avg_delay_days,
         COALESCE(inv.invoice_value,0)  AS invoice_value,
         COALESCE(inv.outstanding,0)    AS outstanding,
         COALESCE(inv.overdue,0)        AS overdue,
         inv.avg_days_to_pay,
         COALESCE(q.events,0)           AS quality_events,
         COALESCE(q.high_sev,0)         AS high_severity_events,
         COALESCE(q.unresolved,0)       AS unresolved_events,
         COALESCE(q.severity_index,0)   AS severity_index,       -- High=3, Medium=2, Low=1
         COALESCE(q.severity_index,0) / NULLIF(po.po_count,0) * 100 AS severity_index_per_100_pos
  FROM vendors v
  LEFT JOIN (SELECT vendor_id,
                    SUM(spend_amount)                                   AS spend,
                    SUM(po_status <> 'Cancelled')                       AS po_count,
                    SUM(po_status = 'Delivered')                        AS delivered_pos,
                    100 * SUM(delivered_on_time) / NULLIF(SUM(po_status='Delivered'),0) AS on_time_delivery_pct,
                    AVG(delivery_delay_days)                            AS avg_delay_days
             FROM vw_po_summary GROUP BY vendor_id) po ON po.vendor_id = v.vendor_id
  LEFT JOIN (SELECT vendor_id,
                    SUM(CASE WHEN invoice_status='Approved' AND in_snapshot THEN invoice_amount END) AS invoice_value,
                    SUM(outstanding_amount)                                         AS outstanding,
                    SUM(CASE WHEN outstanding_amount>0 AND days_past_due_at_snapshot>0 THEN outstanding_amount END) AS overdue,
                    AVG(days_invoice_to_payment)                                    AS avg_days_to_pay
             FROM vw_invoice_position GROUP BY vendor_id) inv ON inv.vendor_id = v.vendor_id
  LEFT JOIN (SELECT vendor_id, COUNT(*) events,
                    SUM(severity='High') high_sev,
                    SUM(resolution_status <> 'Resolved') unresolved,
                    SUM(CASE severity WHEN 'High' THEN 3 WHEN 'Medium' THEN 2 ELSE 1 END) severity_index
             FROM vendor_quality GROUP BY vendor_id) q ON q.vendor_id = v.vendor_id
) x;

-- ---------- V5. GRAIN: 1 row per month (trend) ----------
CREATE OR REPLACE VIEW vw_monthly_trend AS
SELECT m.month_start,
       COALESCE(po.po_count,0) AS po_count, COALESCE(po.spend,0) AS spend,
       COALESCE(inv.invoice_count,0) AS invoice_count, COALESCE(inv.invoice_value,0) AS invoice_value,
       COALESCE(pay.payment_value,0) AS payment_value
FROM (SELECT DISTINCT DATE_FORMAT(po_date,'%Y-%m-01') AS month_start FROM purchase_orders) m
LEFT JOIN (SELECT po_month, SUM(po_status<>'Cancelled') po_count, SUM(spend_amount) spend FROM vw_po_summary GROUP BY po_month) po
       ON po.po_month = m.month_start
LEFT JOIN (SELECT invoice_month, COUNT(*) invoice_count, SUM(invoice_amount) invoice_value
           FROM vw_invoice_position WHERE in_snapshot AND invoice_status='Approved' GROUP BY invoice_month) inv
       ON inv.invoice_month = m.month_start
LEFT JOIN (SELECT DATE_FORMAT(payment_date,'%Y-%m-01') pm, SUM(payment_amount) payment_value
           FROM payments, analysis_config c WHERE payment_status='Completed' AND payment_date <= c.as_of_date GROUP BY pm) pay
       ON pay.pm = m.month_start;
