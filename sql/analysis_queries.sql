-- =====================================================================
-- analysis_queries.sql : Query วิเคราะห์ข้อมูลของระบบวางแผนการผลิตและควบคุมคุณภาพ
-- PostgreSQL บน Supabase | ทดสอบกับข้อมูลจาก 02_seed_data.sql (ข้อมูลตายตัว)
-- รวม 18 คำสั่ง ครบ 4 กลุ่ม (กลุ่มที่ 1: 4 คำสั่ง, 2: 5, 3: 5, 4: 4)
--
-- ผลวิเคราะห์สำคัญ 3 รายการที่ใช้แสดงบน Dashboard และถามผ่าน Chat
--   (a) อัตราของเสียรายเครื่อง      คำสั่งที่ 11  (View: v_defect_rate_by_machine)
--   (b) ผลผลิตรายเดือน              คำสั่งที่ 13  (View: v_monthly_summary)
--   (c) เวลาหยุดเครื่องตามสาเหตุ    คำสั่งที่ 17  (View: v_downtime_by_reason)
-- =====================================================================
SET timezone TO 'Asia/Bangkok';

-- กลุ่มที่ 1. Select Join Tables

-- ---------------------------------------------------------------------
-- คำสั่งที่ 1: รอบการผลิต 10 รอบล่าสุดเป็นของลูกค้ารายไหน ผลิตสินค้าอะไร บนเครื่องไหน โดยใคร และผลิตได้เท่าไรเทียบกับเป้า (INNER JOIN 7 ตาราง)
-- ---------------------------------------------------------------------
SELECT r.run_id,
       to_char(r.start_time, 'YYYY-MM-DD HH24:MI') AS start_time,
       c.customer_name, p.product_name, m.machine_name,
       u.full_name AS operator_name, r.target_qty, r.produced_qty
FROM production_runs r
INNER JOIN production_orders o ON o.order_id = r.order_id
INNER JOIN customers c         ON c.customer_id = o.customer_id
INNER JOIN products p          ON p.product_id = o.product_id
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN operators op        ON op.operator_id = r.operator_id
INNER JOIN users u             ON u.user_id = op.user_id
ORDER BY r.start_time DESC
LIMIT 10;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 2: ของเสียระดับ Critical ที่พบมากที่สุด 10 ครั้งแรก เกิดบนเครื่องไหน ประเภทใด และใครเป็นผู้ตรวจ (INNER JOIN 5 ตาราง)
-- ---------------------------------------------------------------------
SELECT q.inspection_id, m.machine_name, d.defect_name, d.severity,
       u.full_name AS inspector, q.inspected_qty, q.defect_qty
FROM quality_inspections q
INNER JOIN production_runs r ON r.run_id = q.run_id
INNER JOIN machines m        ON m.machine_id = r.machine_id
INNER JOIN defect_types d    ON d.defect_type_id = q.defect_type_id
INNER JOIN users u           ON u.user_id = q.inspector_id
WHERE d.severity = 'Critical'
ORDER BY q.defect_qty DESC
LIMIT 10;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 3: เหตุการณ์หยุดเครื่องที่นานที่สุด 10 อันดับแรก เกิดที่ไลน์และเครื่องไหน เพราะสาเหตุอะไร (INNER JOIN 5 ตาราง)
-- ---------------------------------------------------------------------
SELECT l.downtime_id, pl.line_name, m.machine_name,
       rs.reason_name, rs.category, l.duration_minutes
FROM downtime_logs l
INNER JOIN downtime_reasons rs ON rs.reason_id = l.reason_id
INNER JOIN production_runs r   ON r.run_id = l.run_id
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN production_lines pl ON pl.line_id = m.line_id
ORDER BY l.duration_minutes DESC
LIMIT 10;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 4: ลูกค้ารายใดบ้างที่ไม่มีใบสั่งผลิตที่ยังอยู่ระหว่างผลิต (LEFT JOIN และกรองค่า NULL)
-- ---------------------------------------------------------------------
SELECT c.customer_id, c.customer_name, c.province
FROM customers c
LEFT JOIN production_orders o
       ON o.customer_id = c.customer_id AND o.status = 'in_progress'
WHERE o.order_id IS NULL
ORDER BY c.customer_id;

-- กลุ่มที่ 2. Aggregate Functions

-- ---------------------------------------------------------------------
-- คำสั่งที่ 5: ภาพรวมการผลิตทั้งโรงงานเป็นอย่างไร (ใช้ COUNT(*), COUNT(DISTINCT), SUM, AVG, MIN, MAX ครบทุกฟังก์ชันในคำสั่งเดียว)
-- ---------------------------------------------------------------------
SELECT COUNT(*)                    AS total_runs,
       COUNT(DISTINCT machine_id)  AS machines_used,
       COUNT(DISTINCT order_id)    AS orders_produced,
       SUM(produced_qty)           AS total_produced,
       ROUND(AVG(produced_qty), 2) AS avg_per_run,
       MIN(produced_qty)           AS min_per_run,
       MAX(produced_qty)           AS max_per_run
FROM production_runs;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 6: อัตราของเสียรวมของไลน์ C เป็นเท่าไร (Aggregate ร่วมกับ JOIN 4 ตาราง)
-- ---------------------------------------------------------------------
SELECT pl.line_name,
       SUM(q.inspected_qty) AS total_inspected,
       SUM(q.defect_qty)    AS total_defects,
       ROUND(100.0 * SUM(q.defect_qty) / SUM(q.inspected_qty), 2) AS defect_rate_pct
FROM quality_inspections q
INNER JOIN production_runs r   ON r.run_id = q.run_id
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN production_lines pl ON pl.line_id = m.line_id
WHERE pl.line_name LIKE 'Line C%'
GROUP BY pl.line_name;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 7: ใบสั่งผลิตทั้งหมดมีสถานะอะไรบ้างอย่างละกี่ใบ (Aggregate ร่วมกับ CASE WHEN นับแยกสถานะในแถวเดียว)
-- ---------------------------------------------------------------------
SELECT COUNT(*) AS total_orders,
       SUM(CASE WHEN status = 'completed'   THEN 1 ELSE 0 END) AS completed_orders,
       SUM(CASE WHEN status = 'in_progress' THEN 1 ELSE 0 END) AS in_progress_orders,
       SUM(CASE WHEN status = 'planned'     THEN 1 ELSE 0 END) AS planned_orders,
       ROUND(100.0 * SUM(CASE WHEN status = 'completed' THEN 1 ELSE 0 END) / COUNT(*), 1) AS completed_pct
FROM production_orders;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 8: เวลาหยุดเครื่องรวมเป็นแบบที่วางแผนไว้กี่นาที แบบไม่ได้วางแผนกี่นาที และคิดเป็นกี่เปอร์เซ็นต์ (SUM + CASE WHEN + JOIN)
-- ---------------------------------------------------------------------
SELECT SUM(l.duration_minutes) AS total_downtime_min,
       SUM(CASE WHEN rs.category = 'Planned'   THEN l.duration_minutes ELSE 0 END) AS planned_min,
       SUM(CASE WHEN rs.category = 'Unplanned' THEN l.duration_minutes ELSE 0 END) AS unplanned_min,
       ROUND(100.0 * SUM(CASE WHEN rs.category = 'Unplanned' THEN l.duration_minutes ELSE 0 END)
             / SUM(l.duration_minutes), 1) AS unplanned_pct
FROM downtime_logs l
INNER JOIN downtime_reasons rs ON rs.reason_id = l.reason_id;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 9: กำไรต่อชิ้นของสินค้าทั้งหมดเฉลี่ย สูงสุด และต่ำสุดเท่าไร
-- ---------------------------------------------------------------------
SELECT COUNT(*) AS product_count,
       ROUND(AVG(unit_price - unit_cost), 2) AS avg_margin_per_unit,
       ROUND(MIN(unit_price - unit_cost), 2) AS min_margin_per_unit,
       ROUND(MAX(unit_price - unit_cost), 2) AS max_margin_per_unit
FROM products;

-- กลุ่มที่ 3. Grouping Functions

-- ---------------------------------------------------------------------
-- คำสั่งที่ 10: อัตราของเสียแตกต่างกันตามกะและระดับทักษะของผู้ปฏิบัติงานหรือไม่ (GROUP BY 2 คอลัมน์)
-- ---------------------------------------------------------------------
SELECT sh.shift_name, op.skill_level,
       COUNT(DISTINCT r.run_id) AS run_count,
       SUM(q.inspected_qty)     AS total_inspected,
       SUM(q.defect_qty)        AS total_defects,
       ROUND(100.0 * SUM(q.defect_qty) / SUM(q.inspected_qty), 2) AS defect_rate_pct
FROM production_runs r
INNER JOIN operators op         ON op.operator_id = r.operator_id
INNER JOIN shifts sh            ON sh.shift_id = op.shift_id
INNER JOIN quality_inspections q ON q.run_id = r.run_id
GROUP BY sh.shift_name, op.skill_level
ORDER BY sh.shift_name,
         CASE op.skill_level WHEN 'Junior' THEN 1 WHEN 'Senior' THEN 2 ELSE 3 END;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 11: เครื่องจักรเครื่องไหนมีอัตราของเสียเกิน 6% (GROUP BY + HAVING)
-- ---------------------------------------------------------------------
SELECT m.machine_code, m.machine_name,
       SUM(q.inspected_qty) AS total_inspected,
       SUM(q.defect_qty)    AS total_defects,
       ROUND(100.0 * SUM(q.defect_qty) / SUM(q.inspected_qty), 2) AS defect_rate_pct
FROM quality_inspections q
INNER JOIN production_runs r ON r.run_id = q.run_id
INNER JOIN machines m        ON m.machine_id = r.machine_id
GROUP BY m.machine_id, m.machine_code, m.machine_name
HAVING 100.0 * SUM(q.defect_qty) / SUM(q.inspected_qty) > 6
ORDER BY defect_rate_pct DESC;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 12: ผลผลิตรวมแยกตามไลน์และกะ พร้อมยอดรวมย่อยรายไลน์และยอดรวมทั้งโรงงาน (GROUP BY ROLLUP)
-- ---------------------------------------------------------------------
SELECT COALESCE(pl.line_name, '(ทุกไลน์)') AS line_name,
       COALESCE(sh.shift_name, '(ทุกกะ)')  AS shift_name,
       SUM(r.produced_qty) AS total_produced
FROM production_runs r
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN production_lines pl ON pl.line_id = m.line_id
INNER JOIN operators op        ON op.operator_id = r.operator_id
INNER JOIN shifts sh           ON sh.shift_id = op.shift_id
GROUP BY ROLLUP (pl.line_name, sh.shift_name)
ORDER BY pl.line_name NULLS FIRST, sh.shift_name NULLS FIRST;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 13: ผลผลิตแต่ละเดือน (กรกฎาคมถึงตุลาคม ซึ่งเป็นเดือนที่มีข้อมูลเต็มเดือน) เป็นอย่างไร ยอดสะสมเท่าไร และเดือนที่ดีที่สุด/ต่ำที่สุดจนถึงเดือนนั้นคือเท่าไร (SUM, MAX, MIN แบบ OVER ... ORDER BY)
-- ---------------------------------------------------------------------
WITH monthly AS (
  SELECT date_trunc('month', start_time AT TIME ZONE 'Asia/Bangkok')::date AS month,
         SUM(produced_qty) AS produced
  FROM production_runs
  WHERE start_time >= TIMESTAMPTZ '2026-07-01 00:00+07'
    AND start_time <  TIMESTAMPTZ '2026-11-01 00:00+07'
  GROUP BY 1
)
SELECT month, produced,
       SUM(produced) OVER (ORDER BY month) AS cumulative_produced,
       MAX(produced) OVER (ORDER BY month) AS best_month_so_far,
       MIN(produced) OVER (ORDER BY month) AS lowest_month_so_far
FROM monthly
ORDER BY month;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 14: เครื่องที่ผลิตได้มากที่สุดในแต่ละไลน์คือเครื่องไหน (RANK แบบ PARTITION BY ... ORDER BY)
-- ---------------------------------------------------------------------
SELECT line_name, machine_name, produced, rank_in_line
FROM (
  SELECT pl.line_name, m.machine_name, SUM(r.produced_qty) AS produced,
         RANK() OVER (PARTITION BY pl.line_name ORDER BY SUM(r.produced_qty) DESC) AS rank_in_line
  FROM production_runs r
  INNER JOIN machines m          ON m.machine_id = r.machine_id
  INNER JOIN production_lines pl ON pl.line_id = m.line_id
  GROUP BY pl.line_name, m.machine_name
) ranked
WHERE rank_in_line = 1
ORDER BY line_name;

-- กลุ่มที่ 4. Statistical and Mathematical Functions

-- ---------------------------------------------------------------------
-- คำสั่งที่ 15: ผลผลิตต่อรอบของแต่ละไลน์ผันผวนมากแค่ไหน (STDDEV, VARIANCE และสัมประสิทธิ์การแปรผัน)
-- ---------------------------------------------------------------------
SELECT pl.line_name,
       ROUND(AVG(r.produced_qty), 1)         AS avg_produced,
       ROUND(STDDEV_SAMP(r.produced_qty), 1) AS stddev_produced,
       ROUND(VARIANCE(r.produced_qty), 0)    AS variance_produced,
       ROUND(100.0 * STDDEV_SAMP(r.produced_qty) / AVG(r.produced_qty), 1) AS cv_pct
FROM production_runs r
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN production_lines pl ON pl.line_id = m.line_id
GROUP BY pl.line_name
ORDER BY cv_pct DESC;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 16: สาเหตุการหยุดเครื่องที่พบบ่อยที่สุดของแต่ละไลน์คืออะไร (MODE() WITHIN GROUP)
-- ---------------------------------------------------------------------
SELECT pl.line_name,
       MODE() WITHIN GROUP (ORDER BY rs.reason_name) AS most_common_reason,
       COUNT(*) AS downtime_events
FROM downtime_logs l
INNER JOIN downtime_reasons rs ON rs.reason_id = l.reason_id
INNER JOIN production_runs r   ON r.run_id = l.run_id
INNER JOIN machines m          ON m.machine_id = r.machine_id
INNER JOIN production_lines pl ON pl.line_id = m.line_id
GROUP BY pl.line_name
ORDER BY pl.line_name;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 17: ระยะเวลาหยุดเครื่องของแต่ละสาเหตุ ค่ามัธยฐานและเปอร์เซ็นไทล์ที่ 90 เป็นเท่าไร (PERCENTILE_CONT)
-- ---------------------------------------------------------------------
SELECT rs.reason_name, COUNT(*) AS events,
       ROUND(AVG(l.duration_minutes), 1) AS avg_min,
       ROUND((PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY l.duration_minutes))::numeric, 1) AS median_min,
       ROUND((PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY l.duration_minutes))::numeric, 1) AS p90_min
FROM downtime_logs l
INNER JOIN downtime_reasons rs ON rs.reason_id = l.reason_id
GROUP BY rs.reason_name
ORDER BY events DESC;

-- ---------------------------------------------------------------------
-- คำสั่งที่ 18: เวลาหยุดเครื่องมีความสัมพันธ์กับผลผลิตที่ขาดจากเป้าหรือไม่ (CORR, STDDEV)
-- ---------------------------------------------------------------------
WITH run_dt AS (
  SELECT r.run_id,
         r.target_qty - r.produced_qty AS shortfall,
         COALESCE(SUM(d.duration_minutes), 0) AS downtime_min
  FROM production_runs r
  LEFT JOIN downtime_logs d ON d.run_id = r.run_id
  GROUP BY r.run_id, r.target_qty, r.produced_qty
)
SELECT COUNT(*) AS runs,
       ROUND(CORR(downtime_min, shortfall)::numeric, 3) AS correlation,
       ROUND(AVG(shortfall), 1)                         AS avg_shortfall,
       ROUND(STDDEV_SAMP(shortfall)::numeric, 1)        AS stddev_shortfall
FROM run_dt;
