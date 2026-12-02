-- =====================================================================
-- ไฟล์เสริม : ตัวสร้างข้อมูลจำลองแบบสุ่ม (ไม่จำเป็นต้องรัน)
-- ใช้เมื่ออยากสร้างข้อมูลชุดใหม่ ผลที่ได้จะต่างจาก 02_seed_data.sql เล็กน้อย
-- ถ้าต้องการให้ตรงกับรายงาน ให้ใช้ 02_seed_data.sql (ข้อมูลตายตัว) แทน
-- =====================================================================
SET timezone TO 'Asia/Bangkok';
SELECT setseed(0.2026);

-- ---------- users : 45 แถว ----------
-- id 1-2 admin | 3-7 planner | 8-14 inspector | 15-44 operator | 45 viewer
INSERT INTO users (full_name, email, role)
SELECT
  (ARRAY['Somchai','Somsak','Wichai','Anan','Prasert','Kittipong','Nattapong','Suda',
         'Malee','Pimchanok','Jirayu','Chaiwat','Ratchanee','Thanawat','Orawan'])[1 + g % 15]
  || ' ' ||
  (ARRAY['Srisuk','Jaidee','Rungrueang','Thongdee','Wongsawat','Phanich',
         'Kaewmanee','Boonmee','Saetang','Chantara'])[1 + (g * 7) % 10],
  'user' || LPAD(g::text, 2, '0') || '@factory.test',
  CASE WHEN g <= 2  THEN 'admin'
       WHEN g <= 7  THEN 'planner'
       WHEN g <= 14 THEN 'inspector'
       WHEN g <= 44 THEN 'operator'
       ELSE 'viewer' END
FROM generate_series(1, 45) g
ORDER BY g;

-- ---------- shifts : 3 แถว ----------
INSERT INTO shifts (shift_name, start_time, end_time) VALUES
  ('Morning',   '06:00', '14:00'),
  ('Afternoon', '14:00', '22:00'),
  ('Night',     '22:00', '06:00');

-- ---------- operators : 30 แถว (user_id 15-44) ----------
INSERT INTO operators (user_id, shift_id, skill_level, hire_date)
SELECT g + 14,
       1 + g % 3,
       (ARRAY['Junior','Senior','Lead'])[1 + (g / 3) % 3],
       DATE '2015-01-01' + (g * 97 % 3000)
FROM generate_series(1, 30) g
ORDER BY g;

-- ---------- production_lines : 6 แถว ----------
INSERT INTO production_lines (line_name, location, status) VALUES
  ('Line A - Machining',        'Building 1', 'active'),
  ('Line B - Milling',          'Building 1', 'active'),
  ('Line C - Injection Molding','Building 2', 'active'),
  ('Line D - Pressing',         'Building 2', 'active'),
  ('Line E - Robotic Assembly', 'Building 3', 'active'),
  ('Line F - Packaging',        'Building 3', 'active');

-- ---------- machines : 30 แถว (ไลน์ละ 5 เครื่อง) ----------
INSERT INTO machines (machine_code, machine_name, machine_type, manufacturer, install_year,
                      line_id, status, downtime_cost_per_hour)
SELECT
  'MC-' || LPAD(g::text, 3, '0'),
  (ARRAY['CNC Lathe','CNC Milling','Injection Molder','Hydraulic Press','Robot Arm','Conveyor'])[1 + (g - 1) % 6]
    || ' ' || LPAD(g::text, 2, '0'),
  (ARRAY['CNC Lathe','CNC Milling','Injection Molder','Hydraulic Press','Robot Arm','Conveyor'])[1 + (g - 1) % 6],
  (ARRAY['Fanuc','Siemens','Mitsubishi','Haas','ABB'])[1 + g % 5],
  2012 + g % 12,
  1 + (g - 1) % 6,
  CASE WHEN g % 10 = 0 THEN 'idle' WHEN g % 13 = 0 THEN 'stopped' ELSE 'running' END,
  3000 + (g % 8) * 1500
FROM generate_series(1, 30) g
ORDER BY g;

-- ---------- customers : 30 แถว ----------
INSERT INTO customers (customer_name, email, province)
SELECT
  (ARRAY['Siam','Thai','Bangkok','Eastern','Royal','Golden','Asia','Pacific','Central','Northern'])[1 + g % 10]
  || ' ' ||
  (ARRAY['Auto Parts','Electronics','Machinery','Plastics','Metalworks','Industries'])[1 + g % 6]
  || ' Co., Ltd.',
  'contact' || g || '@customer.test',
  (ARRAY['Bangkok','Samut Prakan','Chonburi','Rayong','Pathum Thani','Ayutthaya','Nonthaburi','Chachoengsao'])[1 + g % 8]
FROM generate_series(1, 30) g
ORDER BY g;

-- ---------- products : 30 แถว ----------
INSERT INTO products (product_code, product_name, unit_cost, unit_price, std_cycle_time_sec)
SELECT 'PRD-' || LPAD(g::text, 3, '0'),
       (ARRAY['Bearing Housing','Gear Shaft','Plastic Cap','Steel Bracket','Pulley','Flange'])[1 + g % 6]
         || ' Model ' || g,
       c, ROUND(c * 1.4, 2), 20 + (g % 10) * 10
FROM (SELECT g, ROUND((20 + random() * 480)::numeric, 2) AS c
      FROM generate_series(1, 30) g) x
ORDER BY g;

-- ---------- defect_types : 10 แถว ----------
INSERT INTO defect_types (defect_name, severity) VALUES
  ('Scratch',                   'Minor'),
  ('Dimension out of tolerance','Major'),
  ('Crack',                     'Critical'),
  ('Burr',                      'Minor'),
  ('Warping',                   'Major'),
  ('Surface porosity',          'Major'),
  ('Misalignment',              'Major'),
  ('Discoloration',             'Minor'),
  ('Short shot',                'Major'),
  ('Contamination',             'Critical');

-- ---------- downtime_reasons : 8 แถว (เรียงจากพบบ่อยไปน้อย) ----------
INSERT INTO downtime_reasons (reason_name, category) VALUES
  ('Machine breakdown',  'Unplanned'),
  ('Material shortage',  'Unplanned'),
  ('Changeover',         'Planned'),
  ('Tool wear',          'Unplanned'),
  ('Quality adjustment', 'Unplanned'),
  ('Operator absence',   'Unplanned'),
  ('Scheduled break',    'Planned'),
  ('Power outage',       'Unplanned');

-- ---------- customers อ้างอิงใน production_orders : 60 แถว ----------
INSERT INTO production_orders (customer_id, product_id, line_id, planner_id, planned_qty, due_date, status, created_at)
SELECT 1 + (g * 11) % 30,
       1 + (g * 7) % 30,
       1 + (g - 1) % 6,
       3 + g % 5,
       (5 + (g * 13) % 46) * 100,
       d + 14,
       CASE WHEN d + 14 <= DATE '2026-10-25' THEN 'completed' ELSE 'in_progress' END,
       d::timestamptz
FROM (SELECT g, DATE '2026-06-25' + (g - 1) * 2 AS d FROM generate_series(1, 60) g) x
ORDER BY g;

-- ---------- production_runs : 300 แถว ----------
-- ใบสั่งละ 5 รอบ | เครื่องต้องอยู่ไลน์เดียวกับใบสั่ง | เวลาเริ่มตามกะของผู้ปฏิบัติงาน
-- produced_qty ใส่ค่าชั่วคราวไว้ก่อน แล้วคำนวณใหม่หลังสร้าง downtime_logs
WITH s AS (
  SELECT g,
         1 + (g - 1) % 60                 AS order_id,
         1 + (random() * 29)::int         AS operator_id,
         (random() * 13)::int             AS day_off,
         240 + (random() * 4)::int * 60   AS run_min
  FROM generate_series(1, 300) g
),
base AS (
  SELECT s.*, o.line_id, o.created_at, pr.std_cycle_time_sec AS ct, sh.start_time AS shift_start
  FROM s
  JOIN production_orders o ON o.order_id = s.order_id
  JOIN products pr         ON pr.product_id = o.product_id
  JOIN operators op        ON op.operator_id = s.operator_id
  JOIN shifts sh           ON sh.shift_id = op.shift_id
)
INSERT INTO production_runs (order_id, machine_id, operator_id, start_time, end_time, target_qty, produced_qty)
SELECT b.order_id, m.machine_id, b.operator_id, st.start_time,
       st.start_time + b.run_min * INTERVAL '1 minute',
       (b.run_min * 60.0 / b.ct)::int,
       (b.run_min * 60.0 / b.ct)::int
FROM base b
CROSS JOIN LATERAL (
  SELECT ((b.created_at AT TIME ZONE 'Asia/Bangkok')::date + b.day_off + b.shift_start)
         AT TIME ZONE 'Asia/Bangkok' AS start_time
) st
CROSS JOIN LATERAL (
  SELECT mm.machine_id FROM machines mm
  WHERE mm.line_id = b.line_id ORDER BY random() LIMIT 1
) m
ORDER BY b.g;

-- ---------- downtime_logs : ~300 แถว ----------
-- จำนวนครั้งที่หยุดต่อรอบแตกต่างตามเครื่อง | สาเหตุกระจายแบบเอียง (Machine breakdown พบบ่อยสุด)
INSERT INTO downtime_logs (run_id, reason_id, started_at, duration_minutes)
SELECT r.run_id,
       1 + floor(power(random(), 2) * 8)::int,
       r.start_time + (random() * (EXTRACT(EPOCH FROM (r.end_time - r.start_time)) / 60 - d.dur))::int * INTERVAL '1 minute',
       d.dur
FROM production_runs r
CROSS JOIN LATERAL generate_series(1, LEAST(3, (random() * random() * (3 + r.machine_id % 5))::int)) k
CROSS JOIN LATERAL (SELECT (10 + random() * random() * 50)::int AS dur WHERE k > 0) d;

-- ---------- คำนวณ produced_qty จากเวลาเดินเครื่องจริง (หักเวลาหยุด) ----------
UPDATE production_runs r
SET produced_qty = GREATEST(0, ((
      EXTRACT(EPOCH FROM (r.end_time - r.start_time)) / 60
      - COALESCE((SELECT SUM(d.duration_minutes) FROM downtime_logs d WHERE d.run_id = r.run_id), 0)
    ) * 60.0 / p.std_cycle_time_sec * (0.85 + random() * 0.15))::int)
FROM production_orders o
JOIN products p ON p.product_id = o.product_id
WHERE o.order_id = r.order_id;

-- ---------- ปรับแผนผลิตให้สมเหตุสมผล ----------
-- planned_qty = ผลรวมเป้าหมายของรอบผลิต x (0.90-1.05) ปัดเป็นหลักร้อย
UPDATE production_orders o
SET planned_qty = GREATEST(100, ROUND(s.total_target * (0.90 + random() * 0.15) / 100.0)::int * 100)
FROM (SELECT order_id, SUM(target_qty) AS total_target
      FROM production_runs GROUP BY order_id) s
WHERE s.order_id = o.order_id;

-- ---------- quality_inspections : 300 แถว (1 รอบผลิต = 1 การตรวจ) ----------
-- อัตราของเสียขึ้นกับเครื่อง (machine_id % 5) และระดับทักษะผู้ปฏิบัติงาน (Junior สูงสุด, Lead ต่ำสุด)
WITH s AS (
  SELECT r.run_id, r.end_time,
         GREATEST(20, r.produced_qty / 5) AS inspected_qty,
         random() * random() * 0.10
           * (1 + (r.machine_id % 5) * 0.5)
           * CASE op.skill_level WHEN 'Junior' THEN 1.5 WHEN 'Senior' THEN 1.0 ELSE 0.7 END AS rate,
         8 + (r.run_id % 7)                AS inspector_id,
         1 + (random() * 9)::int           AS dt
  FROM production_runs r
  JOIN operators op ON op.operator_id = r.operator_id
),
x AS (SELECT s.*, LEAST(s.inspected_qty, (s.inspected_qty * s.rate)::int) AS d FROM s)
INSERT INTO quality_inspections (run_id, inspector_id, defect_type_id, inspected_qty, defect_qty, inspected_at)
SELECT run_id, inspector_id, CASE WHEN d > 0 THEN dt END, inspected_qty, d,
       end_time + INTERVAL '30 minutes'
FROM x
ORDER BY run_id;
