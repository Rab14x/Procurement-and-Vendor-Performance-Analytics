-- =====================================================================
-- 01_schema_and_load.sql   |  Procurement & Vendor Performance Analytics
-- Synthetic dataset, INR. Tested on MySQL-compatible engine (8.x syntax).
--
-- BEFORE YOU RUN (MySQL Workbench on Mac):
--   1. Put the 8 CSVs in one folder, e.g. /Users/YOUR_NAME/procurement_data/
--   2. Find & Replace  /Users/YOUR_NAME/procurement_data/  with your real path (8 places).
--   3. LOAD DATA LOCAL needs two switches:
--        a) Server:  SET GLOBAL local_infile = 1;      (run once, needs admin user)
--        b) Client:  Workbench > Database > Manage Connections > your connection >
--                    Advanced tab > "Others" box > add:  OPT_LOCAL_INFILE=1   then reconnect.
--      If this still fails, use Workbench's "Table Data Import Wizard" instead - but
--      load invoices.csv into stg_invoices_raw (see bottom) because its dates are dd/mm/yy.
-- =====================================================================

CREATE DATABASE IF NOT EXISTS procurement_analytics
  DEFAULT CHARACTER SET utf8mb4;
USE procurement_analytics;

SET FOREIGN_KEY_CHECKS = 0;
DROP TABLE IF EXISTS payments, invoices, po_lines, purchase_orders,
                     vendor_quality, items, departments, vendors;
SET FOREIGN_KEY_CHECKS = 1;

-- ---------- DIMENSIONS ----------
CREATE TABLE vendors (
  vendor_id        VARCHAR(10)  NOT NULL,
  vendor_name      VARCHAR(100) NOT NULL,
  vendor_type      VARCHAR(50)  NOT NULL,
  onboarding_date  DATE         NOT NULL,
  vendor_status    VARCHAR(20)  NOT NULL,
  risk_tier        VARCHAR(10)  NOT NULL,
  is_synthetic     TINYINT(1)   NOT NULL DEFAULT 1,
  PRIMARY KEY (vendor_id),
  CONSTRAINT chk_vendor_risk CHECK (risk_tier IN ('Low','Medium','High'))
) ENGINE=InnoDB;

CREATE TABLE departments (
  department_id    VARCHAR(10)  NOT NULL,
  department_name  VARCHAR(100) NOT NULL,
  PRIMARY KEY (department_id)
) ENGINE=InnoDB;

CREATE TABLE items (
  item_id          VARCHAR(10)  NOT NULL,
  item_name        VARCHAR(100) NOT NULL,
  item_category    VARCHAR(50)  NOT NULL,
  unit_of_measure  VARCHAR(20)  NOT NULL,
  is_synthetic     TINYINT(1)   NOT NULL DEFAULT 1,
  PRIMARY KEY (item_id)
) ENGINE=InnoDB;

-- ---------- FACTS ----------
CREATE TABLE purchase_orders (
  po_id                              VARCHAR(12)   NOT NULL,
  vendor_id                          VARCHAR(10)   NOT NULL,
  department_id                      VARCHAR(10)   NOT NULL,
  po_date                            DATE          NOT NULL,
  expected_delivery_or_service_date  DATE          NOT NULL,
  actual_delivery_or_service_date    DATE          NULL,
  po_status                          VARCHAR(20)   NOT NULL,
  currency                           CHAR(3)       NOT NULL,
  po_amount                          DECIMAL(15,2) NOT NULL,
  delivery_delay_days                INT           NULL,
  is_synthetic                       TINYINT(1)    NOT NULL DEFAULT 1,
  PRIMARY KEY (po_id),
  KEY ix_po_vendor (vendor_id), KEY ix_po_dept (department_id), KEY ix_po_date (po_date),
  CONSTRAINT fk_po_vendor FOREIGN KEY (vendor_id)     REFERENCES vendors(vendor_id),
  CONSTRAINT fk_po_dept   FOREIGN KEY (department_id) REFERENCES departments(department_id),
  CONSTRAINT chk_po_status CHECK (po_status IN ('Open','Delivered','Cancelled'))
) ENGINE=InnoDB;

CREATE TABLE po_lines (
  po_line_id   VARCHAR(12)   NOT NULL,
  po_id        VARCHAR(12)   NOT NULL,
  item_id      VARCHAR(10)   NOT NULL,
  quantity     INT           NOT NULL,
  unit_price   DECIMAL(15,2) NOT NULL,
  line_amount  DECIMAL(15,2) NOT NULL,
  is_synthetic TINYINT(1)    NOT NULL DEFAULT 1,
  PRIMARY KEY (po_line_id),
  KEY ix_pl_po (po_id), KEY ix_pl_item (item_id),
  CONSTRAINT fk_pl_po   FOREIGN KEY (po_id)   REFERENCES purchase_orders(po_id),
  CONSTRAINT fk_pl_item FOREIGN KEY (item_id) REFERENCES items(item_id)
) ENGINE=InnoDB;

CREATE TABLE invoices (
  invoice_id      VARCHAR(12)   NOT NULL,
  po_id           VARCHAR(12)   NOT NULL,
  vendor_id       VARCHAR(10)   NOT NULL,
  invoice_date    DATE          NOT NULL,
  received_date   DATE          NOT NULL,
  approval_date   DATE          NULL,
  due_date        DATE          NOT NULL,
  invoice_amount  DECIMAL(15,2) NOT NULL,
  invoice_status  VARCHAR(20)   NOT NULL,
  is_synthetic    TINYINT(1)    NOT NULL DEFAULT 1,
  PRIMARY KEY (invoice_id),
  KEY ix_inv_po (po_id), KEY ix_inv_vendor (vendor_id), KEY ix_inv_due (due_date),
  CONSTRAINT fk_inv_po     FOREIGN KEY (po_id)     REFERENCES purchase_orders(po_id),
  CONSTRAINT fk_inv_vendor FOREIGN KEY (vendor_id) REFERENCES vendors(vendor_id),
  CONSTRAINT chk_inv_status CHECK (invoice_status IN ('Pending','Approved','Rejected'))
) ENGINE=InnoDB;

CREATE TABLE payments (
  payment_id         VARCHAR(12)   NOT NULL,
  invoice_id         VARCHAR(12)   NOT NULL,
  payment_date       DATE          NOT NULL,
  payment_amount     DECIMAL(15,2) NOT NULL,
  payment_status     VARCHAR(20)   NOT NULL,
  payment_reference  VARCHAR(30)   NULL,
  is_synthetic       TINYINT(1)    NOT NULL DEFAULT 1,
  PRIMARY KEY (payment_id),
  KEY ix_pay_inv (invoice_id), KEY ix_pay_date (payment_date),
  CONSTRAINT fk_pay_inv FOREIGN KEY (invoice_id) REFERENCES invoices(invoice_id)
) ENGINE=InnoDB;

-- NOTE: vendor_quality is an EVENT log (type / severity / resolution), NOT a numeric score.
CREATE TABLE vendor_quality (
  quality_event_id   VARCHAR(12) NOT NULL,
  vendor_id          VARCHAR(10) NOT NULL,
  event_date         DATE        NOT NULL,
  event_type         VARCHAR(40) NOT NULL,
  severity           VARCHAR(10) NOT NULL,
  resolution_status  VARCHAR(20) NOT NULL,
  is_synthetic       TINYINT(1)  NOT NULL DEFAULT 1,
  PRIMARY KEY (quality_event_id),
  KEY ix_vq_vendor (vendor_id),
  CONSTRAINT fk_vq_vendor FOREIGN KEY (vendor_id) REFERENCES vendors(vendor_id),
  CONSTRAINT chk_vq_sev CHECK (severity IN ('Low','Medium','High'))
) ENGINE=InnoDB;

-- ---------- LOAD (parents first) ----------
-- Booleans: invoices.csv says "TRUE\r", the others say "True" -> LOCATE handles both.
-- Blank cells arrive as '' -> NULLIF(...,'') turns them into real NULLs.

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/vendors.csv'
INTO TABLE vendors FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(vendor_id, vendor_name, vendor_type, onboarding_date, vendor_status, risk_tier, @syn)
SET is_synthetic = (LOCATE('TRUE', UPPER(@syn)) > 0);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/departments.csv'
INTO TABLE departments FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(department_id, @dn)
SET department_name = TRIM(TRAILING '\r' FROM @dn);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/items.csv'
INTO TABLE items FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(item_id, item_name, item_category, unit_of_measure, @syn)
SET is_synthetic = (LOCATE('TRUE', UPPER(@syn)) > 0);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/purchase_orders.csv'
INTO TABLE purchase_orders FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(po_id, vendor_id, department_id, po_date, expected_delivery_or_service_date, @act, po_status, currency, po_amount, @delay, @syn)
SET actual_delivery_or_service_date = NULLIF(@act,''),
    delivery_delay_days             = ROUND(NULLIF(@delay,'') + 0),   -- file stores "-1.0"
    is_synthetic                    = (LOCATE('TRUE', UPPER(@syn)) > 0);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/po_lines.csv'
INTO TABLE po_lines FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(po_line_id, po_id, item_id, quantity, unit_price, line_amount, @syn)
SET is_synthetic = (LOCATE('TRUE', UPPER(@syn)) > 0);

-- invoices.csv: dates are dd/mm/yy (e.g. 17/04/26) and the file has Windows (CRLF) line endings.
LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/invoices.csv'
INTO TABLE invoices FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(invoice_id, po_id, vendor_id, @inv_d, @rec_d, @app_d, @due_d, invoice_amount, invoice_status, @syn)
SET invoice_date  = STR_TO_DATE(@inv_d, '%d/%m/%y'),
    received_date = STR_TO_DATE(@rec_d, '%d/%m/%y'),
    approval_date = STR_TO_DATE(NULLIF(@app_d,''), '%d/%m/%y'),
    due_date      = STR_TO_DATE(@due_d, '%d/%m/%y'),
    is_synthetic  = (LOCATE('TRUE', UPPER(@syn)) > 0);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/payments.csv'
INTO TABLE payments FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(payment_id, invoice_id, payment_date, payment_amount, payment_status, payment_reference, @syn)
SET is_synthetic = (LOCATE('TRUE', UPPER(@syn)) > 0);

LOAD DATA LOCAL INFILE '/Users/YOUR_NAME/procurement_data/vendor_quality.csv'
INTO TABLE vendor_quality FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES
(quality_event_id, vendor_id, event_date, event_type, severity, resolution_status, @syn)
SET is_synthetic = (LOCATE('TRUE', UPPER(@syn)) > 0);

-- ---------- POST-LOAD ROW-COUNT CONTROL (expected: 50 / 8 / 20 / 3600 / 7123 / 3412 / 2022 / 500) ----------
SELECT 'vendors' t, COUNT(*) n, 50 expected FROM vendors UNION ALL
SELECT 'departments', COUNT(*), 8 FROM departments UNION ALL
SELECT 'items', COUNT(*), 20 FROM items UNION ALL
SELECT 'purchase_orders', COUNT(*), 3600 FROM purchase_orders UNION ALL
SELECT 'po_lines', COUNT(*), 7123 FROM po_lines UNION ALL
SELECT 'invoices', COUNT(*), 3412 FROM invoices UNION ALL
SELECT 'payments', COUNT(*), 2022 FROM payments UNION ALL
SELECT 'vendor_quality', COUNT(*), 500 FROM vendor_quality;
