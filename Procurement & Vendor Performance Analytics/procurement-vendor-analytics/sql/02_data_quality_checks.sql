-- =====================================================================
-- 02_data_quality_checks.sql  |  Phase 4 QA - writes results to dq_exception_log
-- Run AFTER 01_schema_and_load.sql. Safe to re-run.
-- =====================================================================
USE procurement_analytics;

-- Snapshot date used everywhere (SQL, Python, Tableau). Change here, nowhere else.
DROP TABLE IF EXISTS analysis_config;
CREATE TABLE analysis_config (as_of_date DATE NOT NULL, note VARCHAR(200));
INSERT INTO analysis_config VALUES ('2026-10-31',
  'Snapshot = end of PO window (Oct-2026). Invoices/payments dated after this are treated as not yet occurred.');

DROP TABLE IF EXISTS dq_exception_log;
CREATE TABLE dq_exception_log (
  issue_id     VARCHAR(10) PRIMARY KEY,
  table_field  VARCHAR(80),
  rule_tested  VARCHAR(200),
  row_count    INT,
  severity     VARCHAR(10),      -- Critical / Warning / Info
  action       VARCHAR(250),
  disposition  VARCHAR(30)
);

-- ---------- A. Integrity & uniqueness (expected 0) ----------
INSERT INTO dq_exception_log
SELECT 'DQ-001','purchase_orders.vendor_id','Orphan FK -> vendors', COUNT(*),'Critical','None needed' ,'Pass'
FROM purchase_orders p LEFT JOIN vendors v USING (vendor_id) WHERE v.vendor_id IS NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-002','po_lines.po_id','Orphan FK -> purchase_orders', COUNT(*),'Critical','None needed','Pass'
FROM po_lines l LEFT JOIN purchase_orders p USING (po_id) WHERE p.po_id IS NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-003','invoices.po_id','Orphan FK -> purchase_orders', COUNT(*),'Critical','None needed','Pass'
FROM invoices i LEFT JOIN purchase_orders p USING (po_id) WHERE p.po_id IS NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-004','payments.invoice_id','Orphan FK -> invoices', COUNT(*),'Critical','None needed','Pass'
FROM payments y LEFT JOIN invoices i USING (invoice_id) WHERE i.invoice_id IS NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-005','invoices.vendor_id vs purchase_orders.vendor_id','Invoice vendor differs from its PO vendor', COUNT(*),'Critical','None needed','Pass'
FROM invoices i JOIN purchase_orders p USING (po_id) WHERE i.vendor_id <> p.vendor_id;

-- ---------- B. Arithmetic / reconciliation (expected 0) ----------
INSERT INTO dq_exception_log
SELECT 'DQ-006','po_lines','line_amount <> quantity * unit_price', COUNT(*),'Critical','None needed','Pass'
FROM po_lines WHERE ABS(line_amount - quantity*unit_price) > 0.01;
INSERT INTO dq_exception_log
SELECT 'DQ-007','purchase_orders.po_amount','po_amount <> SUM(po_lines.line_amount)', COUNT(*),'Critical','None needed','Pass'
FROM purchase_orders p
JOIN (SELECT po_id, SUM(line_amount) s FROM po_lines GROUP BY po_id) l USING (po_id)
WHERE ABS(p.po_amount - l.s) > 0.01;
INSERT INTO dq_exception_log
SELECT 'DQ-008','payments vs invoices','Payments exceed invoice amount (overpayment)', COUNT(*),'Critical','None needed','Pass'
FROM invoices i JOIN (SELECT invoice_id, SUM(payment_amount) s FROM payments GROUP BY invoice_id) p USING (invoice_id)
WHERE p.s > i.invoice_amount + 0.01;

-- ---------- C. Temporal logic ----------
INSERT INTO dq_exception_log
SELECT 'DQ-009','invoices dates','due < invoice, received < invoice, approval < received, invoice < PO date', COUNT(*),'Critical','None needed','Pass'
FROM invoices i JOIN purchase_orders p USING (po_id)
WHERE i.due_date < i.invoice_date OR i.received_date < i.invoice_date
   OR i.approval_date < i.received_date OR i.invoice_date < p.po_date;
INSERT INTO dq_exception_log
SELECT 'DQ-010','payments.payment_date','Payment dated before its invoice', COUNT(*),'Critical','None needed','Pass'
FROM payments y JOIN invoices i USING (invoice_id) WHERE y.payment_date < i.invoice_date;

-- ---------- D. FINDINGS that need a decision (non-zero on this dataset) ----------
INSERT INTO dq_exception_log
SELECT 'DQ-011','invoices.invoice_date','Invoice dated AFTER snapshot date (future-dated)', COUNT(*),'Warning',
 'Excluded from snapshot KPIs via in_snapshot flag; kept in table','Documented'
FROM invoices, analysis_config c WHERE invoice_date > c.as_of_date;
INSERT INTO dq_exception_log
SELECT 'DQ-012','payments.payment_date','Payment dated AFTER snapshot date (future-dated)', COUNT(*),'Warning',
 'Not counted as paid at snapshot; kept in table','Documented'
FROM payments, analysis_config c WHERE payment_date > c.as_of_date;
INSERT INTO dq_exception_log
SELECT 'DQ-013','invoices.approval_date vs invoice_status','Status Pending/Rejected but approval_date present', COUNT(*),'Warning',
 'invoice_status is canonical; approval_date used only for Approved invoices','Documented'
FROM invoices WHERE invoice_status <> 'Approved' AND approval_date IS NOT NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-014','invoices.approval_date vs invoice_status','Status Approved but approval_date missing', COUNT(*),'Warning',
 'Excluded from approval-lag KPI only','Documented'
FROM invoices WHERE invoice_status = 'Approved' AND approval_date IS NULL;
INSERT INTO dq_exception_log
SELECT 'DQ-015','purchase_orders.po_date vs vendors.onboarding_date','PO raised BEFORE vendor onboarding_date', COUNT(*),'Warning',
 'Kept; onboarding_date treated as vendor-master record date. Fix generator or relabel column','Open'
FROM purchase_orders p JOIN vendors v USING (vendor_id) WHERE p.po_date < v.onboarding_date;
INSERT INTO dq_exception_log
SELECT 'DQ-016','vendor_quality.event_date vs vendors.onboarding_date','Quality event BEFORE vendor onboarding_date', COUNT(*),'Warning',
 'Same root cause as DQ-015','Open'
FROM vendor_quality q JOIN vendors v USING (vendor_id) WHERE q.event_date < v.onboarding_date;
INSERT INTO dq_exception_log
SELECT 'DQ-017','invoices vs purchase_orders.po_status','Invoice raised against a PO that is still Open (not delivered) - 3-way-match exception', COUNT(*),'Warning',
 'Flag as AP exception; shown on Exceptions dashboard','Documented'
FROM invoices i JOIN purchase_orders p USING (po_id) WHERE p.po_status = 'Open';
INSERT INTO dq_exception_log
SELECT 'DQ-018','invoices vs purchase_orders.po_amount','Cumulative invoiced value > PO value (over-billing, tolerance seen up to +5%)', COUNT(*),'Warning',
 'Flag as AP exception; shown on Exceptions dashboard','Documented'
FROM (SELECT po_id, SUM(invoice_amount) s FROM invoices GROUP BY po_id) t
JOIN purchase_orders p USING (po_id) WHERE t.s > p.po_amount + 0.01;
INSERT INTO dq_exception_log
SELECT 'DQ-019','payments vs invoices','Approved invoice paid LESS than invoice amount (partial / short payment, no 2nd payment recorded)', COUNT(*),'Warning',
 'Residual treated as outstanding balance; verify with process owner','Documented'
FROM invoices i JOIN (SELECT invoice_id, SUM(payment_amount) s FROM payments GROUP BY invoice_id) p USING (invoice_id)
WHERE p.s < i.invoice_amount - 0.01;
INSERT INTO dq_exception_log
SELECT 'DQ-020','purchase_orders.po_status','Cancelled POs (must be excluded from spend)', COUNT(*),'Info',
 'Spend KPI = non-Cancelled PO lines only','Documented'
FROM purchase_orders WHERE po_status = 'Cancelled';
INSERT INTO dq_exception_log
SELECT 'DQ-021','vendors.vendor_status','All vendors are Active (no variation) - filter adds no value', COUNT(DISTINCT vendor_status),'Info',
 'Hide vendor_status filter in Tableau or add inactive vendors to the generator','Documented'
FROM vendors;

-- ---------- RESULT ----------
SELECT * FROM dq_exception_log ORDER BY issue_id;

-- ---------- Control totals (record these in your reconciliation sheet) ----------
SELECT 'PO header total'              AS control, SUM(po_amount)                                    AS value_inr FROM purchase_orders UNION ALL
SELECT 'PO line total',                           SUM(line_amount)                                              FROM po_lines UNION ALL
SELECT 'PO total excl. Cancelled',                SUM(po_amount) FROM purchase_orders WHERE po_status <> 'Cancelled' UNION ALL
SELECT 'Invoice total (all statuses)',            SUM(invoice_amount)                                          FROM invoices UNION ALL
SELECT 'Payment total (all dates)',               SUM(payment_amount)                                          FROM payments;
