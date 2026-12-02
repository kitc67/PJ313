-- =====================================================================
-- ไฟล์ที่ 3/3 : Views (9 ตัว)
-- ผลิต/แผน : v_order_achievement (ผลิตได้กี่ % ของแผน), v_line_summary
-- คุณภาพ   : v_defect_rate_by_machine, v_defect_by_type, v_operator_performance
-- เครื่องจักร : v_oee_by_machine, v_downtime_by_reason
-- Dashboard : v_dashboard_kpi, v_monthly_summary
-- security_invoker = true  => View ใช้สิทธิ์/RLS ของผู้เรียก (ปลอดภัยบน Supabase)
-- การจัดกลุ่มรายเดือนใช้ AT TIME ZONE 'Asia/Bangkok' เพื่อให้ตรงเวลาไทยเสมอ
-- =====================================================================

-- ผลิตได้เทียบกับแผนรายใบสั่งผลิต
CREATE OR REPLACE VIEW v_order_achievement WITH (security_invoker = true) AS
SELECT o.order_id, c.customer_name, p.product_code, p.product_name, pl.line_name,
       o.planned_qty,
       COALESCE(SUM(r.produced_qty), 0) AS produced_qty,
       ROUND(100.0 * COALESCE(SUM(r.produced_qty), 0) / o.planned_qty, 2) AS achievement_pct,
       o.due_date, o.status
FROM production_orders o
JOIN customers c         ON c.customer_id = o.customer_id
JOIN products p          ON p.product_id = o.product_id
JOIN production_lines pl ON pl.line_id = o.line_id
LEFT JOIN production_runs r ON r.order_id = o.order_id
GROUP BY o.order_id, c.customer_name, p.product_code, p.product_name, pl.line_name,
         o.planned_qty, o.due_date, o.status;

-- สรุปรายไลน์ผลิต : ผลผลิต เป้าหมาย อัตราของเสีย และเวลาหยุดเครื่อง
CREATE OR REPLACE VIEW v_line_summary WITH (security_invoker = true) AS
WITH run_agg AS (
  SELECT m.line_id, COUNT(*) AS run_count,
         SUM(r.target_qty) AS target_qty, SUM(r.produced_qty) AS produced_qty
  FROM production_runs r JOIN machines m ON m.machine_id = r.machine_id
  GROUP BY m.line_id
),
def_agg AS (
  SELECT m.line_id, SUM(q.inspected_qty) AS inspected, SUM(q.defect_qty) AS defects
  FROM quality_inspections q
  JOIN production_runs r ON r.run_id = q.run_id
  JOIN machines m        ON m.machine_id = r.machine_id
  GROUP BY m.line_id
),
dt_agg AS (
  SELECT m.line_id, SUM(d.duration_minutes) AS downtime_min
  FROM downtime_logs d
  JOIN production_runs r ON r.run_id = d.run_id
  JOIN machines m        ON m.machine_id = r.machine_id
  GROUP BY m.line_id
)
SELECT pl.line_id, pl.line_name,
       (SELECT COUNT(*) FROM machines mm WHERE mm.line_id = pl.line_id) AS machine_count,
       ra.run_count, ra.target_qty, ra.produced_qty,
       ROUND(100.0 * ra.produced_qty / NULLIF(ra.target_qty, 0), 2)     AS target_achievement_pct,
       ROUND(100.0 * da.defects / NULLIF(da.inspected, 0), 2)           AS defect_rate_pct,
       ROUND(COALESCE(dt.downtime_min, 0) / 60.0, 2)                    AS downtime_hours
FROM production_lines pl
JOIN run_agg ra      ON ra.line_id = pl.line_id
LEFT JOIN def_agg da ON da.line_id = pl.line_id
LEFT JOIN dt_agg dt  ON dt.line_id = pl.line_id;

-- อัตราของเสียต่อเครื่อง
CREATE OR REPLACE VIEW v_defect_rate_by_machine WITH (security_invoker = true) AS
SELECT m.machine_id, m.machine_code, m.machine_name, pl.line_name,
       COUNT(DISTINCT r.run_id)  AS run_count,
       SUM(q.inspected_qty)      AS total_inspected,
       SUM(q.defect_qty)         AS total_defects,
       ROUND(100.0 * SUM(q.defect_qty) / NULLIF(SUM(q.inspected_qty), 0), 2) AS defect_rate_pct
FROM machines m
JOIN production_lines pl        ON pl.line_id = m.line_id
LEFT JOIN production_runs r     ON r.machine_id = m.machine_id
LEFT JOIN quality_inspections q ON q.run_id = r.run_id
GROUP BY m.machine_id, m.machine_code, m.machine_name, pl.line_name;

-- สัดส่วนของเสียแยกตามประเภท
CREATE OR REPLACE VIEW v_defect_by_type WITH (security_invoker = true) AS
SELECT d.defect_type_id, d.defect_name, d.severity,
       COUNT(q.inspection_id)         AS inspection_count,
       COALESCE(SUM(q.defect_qty), 0) AS total_defect_qty,
       ROUND(100.0 * SUM(q.defect_qty) / NULLIF(SUM(SUM(q.defect_qty)) OVER (), 0), 2) AS pct_of_all_defects
FROM defect_types d
LEFT JOIN quality_inspections q ON q.defect_type_id = d.defect_type_id
GROUP BY d.defect_type_id, d.defect_name, d.severity;

-- ผลงานผู้ปฏิบัติงาน : ผลผลิตและอัตราของเสีย แยกตามกะและระดับทักษะ
CREATE OR REPLACE VIEW v_operator_performance WITH (security_invoker = true) AS
WITH insp AS (
  SELECT run_id, SUM(inspected_qty) AS inspected, SUM(defect_qty) AS defects
  FROM quality_inspections GROUP BY run_id
)
SELECT op.operator_id, u.full_name, sh.shift_name, op.skill_level,
       COUNT(r.run_id)                AS run_count,
       COALESCE(SUM(r.produced_qty), 0) AS total_produced,
       ROUND(100.0 * SUM(i.defects) / NULLIF(SUM(i.inspected), 0), 2) AS defect_rate_pct
FROM operators op
JOIN users u   ON u.user_id = op.user_id
JOIN shifts sh ON sh.shift_id = op.shift_id
LEFT JOIN production_runs r ON r.operator_id = op.operator_id
LEFT JOIN insp i            ON i.run_id = r.run_id
GROUP BY op.operator_id, u.full_name, sh.shift_name, op.skill_level;

-- OEE = Availability x Performance x Quality ต่อเครื่อง
--   Availability = เวลาเดินเครื่องจริง (หักเวลาหยุด) / เวลาตามแผนของรอบผลิต
--   Performance  = (ผลิตได้ x cycle time มาตรฐาน) / เวลาเดินเครื่องจริง (สูงสุด 100%)
--   Quality      = 1 - ของเสีย / จำนวนที่ตรวจ (คิดจากตัวอย่างที่ตรวจ)
CREATE OR REPLACE VIEW v_oee_by_machine WITH (security_invoker = true) AS
WITH insp AS (
  SELECT run_id, SUM(inspected_qty) AS inspected, SUM(defect_qty) AS defects
  FROM quality_inspections GROUP BY run_id
),
dt AS (
  SELECT run_id, SUM(duration_minutes) AS downtime_min FROM downtime_logs GROUP BY run_id
),
run_calc AS (
  SELECT r.machine_id, r.run_id,
         (EXTRACT(EPOCH FROM (r.end_time - r.start_time)) / 60)::numeric AS planned_min,
         COALESCE(d.downtime_min, 0) AS downtime_min,
         r.produced_qty, pr.std_cycle_time_sec,
         COALESCE(i.inspected, 0) AS inspected,
         COALESCE(i.defects, 0)   AS defects
  FROM production_runs r
  JOIN production_orders o ON o.order_id = r.order_id
  JOIN products pr         ON pr.product_id = o.product_id
  LEFT JOIN dt d           ON d.run_id = r.run_id
  LEFT JOIN insp i         ON i.run_id = r.run_id
),
agg AS (
  SELECT machine_id,
         COUNT(*)                                        AS run_count,
         SUM(planned_min)                                AS planned_min,
         SUM(planned_min - downtime_min)                 AS operating_min,
         SUM(produced_qty * std_cycle_time_sec / 60.0)   AS ideal_min,
         SUM(inspected)::numeric                         AS inspected,
         SUM(defects)::numeric                           AS defects
  FROM run_calc GROUP BY machine_id
)
SELECT m.machine_id, m.machine_code, m.machine_name, pl.line_name, a.run_count,
       ROUND(a.operating_min / NULLIF(a.planned_min, 0) * 100, 2)                      AS availability_pct,
       ROUND(LEAST(1, a.ideal_min / NULLIF(a.operating_min, 0)) * 100, 2)              AS performance_pct,
       ROUND((1 - a.defects / NULLIF(a.inspected, 0)) * 100, 2)                        AS quality_pct,
       ROUND(a.operating_min / NULLIF(a.planned_min, 0)
             * LEAST(1, a.ideal_min / NULLIF(a.operating_min, 0))
             * (1 - a.defects / NULLIF(a.inspected, 0)) * 100, 2)                      AS oee_pct
FROM machines m
JOIN production_lines pl ON pl.line_id = m.line_id
JOIN agg a               ON a.machine_id = m.machine_id;

-- เวลาหยุดเครื่องแยกตามสาเหตุ (ใช้ทำแผนภูมิ Pareto)
CREATE OR REPLACE VIEW v_downtime_by_reason WITH (security_invoker = true) AS
SELECT rs.reason_id, rs.reason_name, rs.category,
       COUNT(d.downtime_id)                  AS event_count,
       COALESCE(SUM(d.duration_minutes), 0)  AS total_minutes,
       ROUND(AVG(d.duration_minutes), 2)     AS avg_minutes_per_event,
       ROUND(100.0 * SUM(d.duration_minutes) / NULLIF(SUM(SUM(d.duration_minutes)) OVER (), 0), 2) AS pct_of_total
FROM downtime_reasons rs
LEFT JOIN downtime_logs d ON d.reason_id = rs.reason_id
GROUP BY rs.reason_id, rs.reason_name, rs.category;

-- ---------- Views สำหรับ Dashboard ----------

-- ตัวชี้วัดภาพรวม (1 แถว) สำหรับการ์ดสรุปบนหน้าเว็บ
CREATE OR REPLACE VIEW v_dashboard_kpi WITH (security_invoker = true) AS
SELECT
  (SELECT COUNT(*) FROM machines)                                   AS machine_count,
  (SELECT COUNT(*) FROM machines WHERE status <> 'running')         AS machines_not_running,
  (SELECT COUNT(*) FROM production_orders WHERE status = 'in_progress') AS orders_in_progress,
  (SELECT SUM(produced_qty) FROM production_runs)                   AS total_produced,
  (SELECT ROUND(100.0 * SUM(defect_qty) / NULLIF(SUM(inspected_qty), 0), 2)
     FROM quality_inspections)                                      AS overall_defect_rate_pct,
  (SELECT ROUND(SUM(duration_minutes) / 60.0, 2) FROM downtime_logs) AS total_downtime_hours;

-- สรุปรายเดือน (เวลาไทย) : ผลผลิต เวลาหยุด อัตราของเสีย (สำหรับกราฟแนวโน้ม)
CREATE OR REPLACE VIEW v_monthly_summary WITH (security_invoker = true) AS
WITH prod AS (
  SELECT date_trunc('month', start_time AT TIME ZONE 'Asia/Bangkok')::date AS month,
         COUNT(*) AS run_count, SUM(produced_qty) AS total_produced, SUM(target_qty) AS total_target
  FROM production_runs GROUP BY 1
),
dt AS (
  SELECT date_trunc('month', r.start_time AT TIME ZONE 'Asia/Bangkok')::date AS month,
         SUM(d.duration_minutes) AS downtime_min
  FROM downtime_logs d JOIN production_runs r ON r.run_id = d.run_id GROUP BY 1
),
def AS (
  SELECT date_trunc('month', r.start_time AT TIME ZONE 'Asia/Bangkok')::date AS month,
         SUM(q.defect_qty) AS defects, SUM(q.inspected_qty) AS inspected
  FROM quality_inspections q JOIN production_runs r ON r.run_id = q.run_id GROUP BY 1
)
SELECT p.month, p.run_count, p.total_target, p.total_produced,
       COALESCE(d.downtime_min, 0) AS total_downtime_min,
       ROUND(100.0 * f.defects / NULLIF(f.inspected, 0), 2) AS defect_rate_pct
FROM prod p
LEFT JOIN dt  d USING (month)
LEFT JOIN def f USING (month)
ORDER BY p.month;

-- ---------- สิทธิ์ของ Views (ให้เฉพาะผู้ล็อกอิน) ----------
GRANT SELECT ON v_order_achievement, v_line_summary, v_defect_rate_by_machine,
                v_defect_by_type, v_operator_performance, v_oee_by_machine,
                v_downtime_by_reason, v_dashboard_kpi, v_monthly_summary
TO authenticated;
