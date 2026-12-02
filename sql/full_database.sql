-- =====================================================================
-- ระบบจัดการข้อมูลการวางแผนการผลิตและควบคุมคุณภาพ
-- (Production Planning & Quality Control Information System)
-- ไฟล์ที่ 1/3 : สร้างตาราง + Constraint + Index + RLS + เขตเวลาไทย (+07)
-- รันบน Supabase SQL Editor (PostgreSQL 15+)
-- ทุกตารางอยู่ใน schema เดียวกัน (public) และเชื่อมกันด้วย Foreign Key จึงเห็นความสัมพันธ์ครบในหน้า Schema Visualizer
-- ลำดับการรัน: 01_schema.sql -> 02_seed_data.sql -> 03_views.sql
-- =====================================================================
-- กลุ่มตาราง (14 ตาราง)
--   ผู้ใช้/บุคลากร : users, shifts, operators
--   โรงงาน         : production_lines, machines
--   การผลิต        : customers, products, production_orders, production_runs
--   คุณภาพ         : defect_types, quality_inspections
--   การหยุดเครื่อง : downtime_reasons, downtime_logs
--   Chat           : chat_logs
-- =====================================================================

-- ---------- ส่วนที่ 1 : เขตเวลาไทย (UTC+07:00) ----------
-- ตั้งค่าให้ฐานข้อมูลนี้แสดงและตีความเวลาเป็น Asia/Bangkok (มีผลกับการเชื่อมต่อใหม่)
DO $$ BEGIN
  EXECUTE format('ALTER DATABASE %I SET timezone TO %L', current_database(), 'Asia/Bangkok');
END $$;
SET timezone TO 'Asia/Bangkok';   -- มีผลกับ session ปัจจุบันทันที

-- ---------- ส่วนที่ 2 : ลบของเดิม (รันซ้ำได้ ระวัง: ข้อมูลเดิมจะหาย) ----------
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
DROP FUNCTION IF EXISTS public.handle_new_user() CASCADE;
DROP TABLE IF EXISTS chat_logs, quality_inspections, defect_types, downtime_logs,
  downtime_reasons, production_runs, production_orders, products, customers,
  operators, shifts, machines, production_lines, users CASCADE;
-- ตารางของเวอร์ชันเก่า (ฝั่งบำรุงรักษา) ถ้ามีค้างอยู่ให้ลบทิ้งด้วย
DROP TABLE IF EXISTS parts_used, maintenance_schedules, work_orders, spare_parts, technicians CASCADE;

-- ---------- ส่วนที่ 3 : สร้างตาราง ----------

-- ผู้ใช้ระบบ ผูกกับ Supabase Auth ผ่าน auth_id
CREATE TABLE users (
  user_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  auth_id     UUID UNIQUE,   -- รหัสผู้ใช้จาก Supabase Auth (auth.users.id) เติมอัตโนมัติด้วย Trigger ท้ายไฟล์
  full_name   TEXT NOT NULL,
  email       TEXT NOT NULL UNIQUE,
  role        TEXT NOT NULL DEFAULT 'viewer'
              CHECK (role IN ('admin','planner','inspector','operator','viewer')),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- กะการทำงาน
CREATE TABLE shifts (
  shift_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  shift_name  TEXT NOT NULL UNIQUE,
  start_time  TIME NOT NULL,
  end_time    TIME NOT NULL
);

-- ผู้ปฏิบัติงานเครื่องจักร (1 คน = 1 user, สังกัด 1 กะ)
CREATE TABLE operators (
  operator_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id      BIGINT NOT NULL UNIQUE REFERENCES users(user_id),
  shift_id     BIGINT NOT NULL REFERENCES shifts(shift_id),
  skill_level  TEXT NOT NULL CHECK (skill_level IN ('Junior','Senior','Lead')),
  hire_date    DATE
);

-- ไลน์ผลิต
CREATE TABLE production_lines (
  line_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  line_name  TEXT NOT NULL UNIQUE,
  location   TEXT,
  status     TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive'))
);

-- เครื่องจักร
CREATE TABLE machines (
  machine_id              BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  machine_code            TEXT NOT NULL UNIQUE,
  machine_name            TEXT NOT NULL,
  machine_type            TEXT NOT NULL,
  manufacturer            TEXT,
  install_year            INT CHECK (install_year BETWEEN 1990 AND 2100),
  line_id                 BIGINT NOT NULL REFERENCES production_lines(line_id),
  status                  TEXT NOT NULL DEFAULT 'running'
                          CHECK (status IN ('running','idle','stopped')),
  downtime_cost_per_hour  NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (downtime_cost_per_hour >= 0)
);

-- ลูกค้า
CREATE TABLE customers (
  customer_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_name  TEXT NOT NULL,
  email          TEXT UNIQUE,
  province       TEXT
);

-- สินค้าที่ผลิต
CREATE TABLE products (
  product_id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  product_code        TEXT NOT NULL UNIQUE,
  product_name        TEXT NOT NULL,
  unit_cost           NUMERIC(10,2) NOT NULL CHECK (unit_cost >= 0),
  unit_price          NUMERIC(10,2) NOT NULL CHECK (unit_price >= 0),
  std_cycle_time_sec  INT NOT NULL CHECK (std_cycle_time_sec > 0)   -- เวลาผลิตมาตรฐานต่อชิ้น (วินาที)
);

-- ใบสั่งผลิต
CREATE TABLE production_orders (
  order_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id  BIGINT NOT NULL REFERENCES customers(customer_id),
  product_id   BIGINT NOT NULL REFERENCES products(product_id),
  line_id      BIGINT NOT NULL REFERENCES production_lines(line_id),
  planner_id   BIGINT NOT NULL REFERENCES users(user_id),
  planned_qty  INT NOT NULL CHECK (planned_qty > 0),
  due_date     DATE NOT NULL,
  status       TEXT NOT NULL DEFAULT 'planned'
               CHECK (status IN ('planned','in_progress','completed','cancelled')),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- รอบการผลิตจริง
CREATE TABLE production_runs (
  run_id        BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  order_id      BIGINT NOT NULL REFERENCES production_orders(order_id),
  machine_id    BIGINT NOT NULL REFERENCES machines(machine_id),
  operator_id   BIGINT NOT NULL REFERENCES operators(operator_id),
  start_time    TIMESTAMPTZ NOT NULL,
  end_time      TIMESTAMPTZ NOT NULL,
  target_qty    INT NOT NULL CHECK (target_qty >= 0),
  produced_qty  INT NOT NULL CHECK (produced_qty >= 0),
  CHECK (end_time > start_time)
);

-- สาเหตุการหยุดเครื่อง
CREATE TABLE downtime_reasons (
  reason_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  reason_name  TEXT NOT NULL UNIQUE,
  category     TEXT NOT NULL CHECK (category IN ('Planned','Unplanned'))
);

-- บันทึกการหยุดเครื่องในแต่ละรอบผลิต
CREATE TABLE downtime_logs (
  downtime_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id            BIGINT NOT NULL REFERENCES production_runs(run_id) ON DELETE CASCADE,
  reason_id         BIGINT NOT NULL REFERENCES downtime_reasons(reason_id),
  started_at        TIMESTAMPTZ NOT NULL,
  duration_minutes  INT NOT NULL CHECK (duration_minutes > 0)
);

-- ประเภทของเสีย
CREATE TABLE defect_types (
  defect_type_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  defect_name     TEXT NOT NULL UNIQUE,
  severity        TEXT NOT NULL CHECK (severity IN ('Minor','Major','Critical'))
);

-- ผลการตรวจสอบคุณภาพ
CREATE TABLE quality_inspections (
  inspection_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id          BIGINT NOT NULL REFERENCES production_runs(run_id) ON DELETE CASCADE,
  inspector_id    BIGINT NOT NULL REFERENCES users(user_id),
  defect_type_id  BIGINT REFERENCES defect_types(defect_type_id),
  inspected_qty   INT NOT NULL CHECK (inspected_qty > 0),
  defect_qty      INT NOT NULL DEFAULT 0 CHECK (defect_qty >= 0),
  inspected_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (defect_qty <= inspected_qty),
  CHECK (defect_qty = 0 OR defect_type_id IS NOT NULL)
);

-- ประวัติ Chat (งานโบนัส)
CREATE TABLE chat_logs (
  log_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id        BIGINT REFERENCES users(user_id) ON DELETE SET NULL,
  question       TEXT NOT NULL,
  generated_sql  TEXT,
  answer         TEXT,
  row_count      INT,
  is_success     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- ส่วนที่ 4 : Index บน Foreign Key ----------
CREATE INDEX idx_operators_shift     ON operators(shift_id);
CREATE INDEX idx_machines_line       ON machines(line_id);
CREATE INDEX idx_po_customer         ON production_orders(customer_id);
CREATE INDEX idx_po_product          ON production_orders(product_id);
CREATE INDEX idx_po_line             ON production_orders(line_id);
CREATE INDEX idx_pr_order            ON production_runs(order_id);
CREATE INDEX idx_pr_machine_time     ON production_runs(machine_id, start_time);
CREATE INDEX idx_pr_operator         ON production_runs(operator_id);
CREATE INDEX idx_dl_run              ON downtime_logs(run_id);
CREATE INDEX idx_dl_reason           ON downtime_logs(reason_id);
CREATE INDEX idx_qi_run              ON quality_inspections(run_id);
CREATE INDEX idx_qi_defect_type      ON quality_inspections(defect_type_id);
CREATE INDEX idx_chat_user           ON chat_logs(user_id);

-- ---------- ส่วนที่ 5 : Row Level Security + สิทธิ์ ----------
-- ให้เฉพาะผู้ที่ล็อกอิน (authenticated) เข้าถึงข้อมูลได้ ผู้ที่ไม่ล็อกอิน (anon) เข้าไม่ได้เลย
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'users','shifts','operators','production_lines','machines','customers','products',
    'production_orders','production_runs','downtime_reasons','downtime_logs',
    'defect_types','quality_inspections','chat_logs'
  ] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format(
      'CREATE POLICY "authenticated full access" ON %I FOR ALL TO authenticated USING (true) WITH CHECK (true)', t);
  END LOOP;
END $$;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;

-- ---------- ส่วนที่ 6 : Trigger สร้างแถวใน users อัตโนมัติเมื่อสมัครผ่าน Supabase Auth ----------
CREATE FUNCTION public.handle_new_user() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.users (auth_id, full_name, email, role)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
    NEW.email,
    'viewer'
  )
  ON CONFLICT (email) DO UPDATE SET auth_id = EXCLUDED.auth_id;
  RETURN NEW;
END $$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();
-- =====================================================================
-- ไฟล์ที่ 2/3 : ข้อมูลจำลอง (Mock Data) แบบค่าตายตัว
-- รันหลัง 01_schema.sql  ข้อมูลเหมือนกันทุกครั้งทุกเครื่อง จึงได้ผลวิเคราะห์ตรงกับรายงาน
-- เวลาทุกค่าเป็นเขตเวลาไทย (+07)
-- (ตัวสร้างข้อมูลแบบสุ่มเดิมเก็บไว้ที่ 02b_seed_generator.sql)
-- =====================================================================
SET timezone TO 'Asia/Bangkok';

-- ---------- users : 45 แถว ----------
INSERT INTO users (user_id, auth_id, full_name, email, role, created_at) OVERRIDING SYSTEM VALUE VALUES
('1', NULL, 'Somsak Boonmee', 'user01@factory.test', 'admin', '2026-11-12 14:51:28.423369+07'),
('2', NULL, 'Wichai Wongsawat', 'user02@factory.test', 'admin', '2026-11-12 14:51:28.423369+07'),
('3', NULL, 'Anan Jaidee', 'user03@factory.test', 'planner', '2026-11-12 14:51:28.423369+07'),
('4', NULL, 'Prasert Saetang', 'user04@factory.test', 'planner', '2026-11-12 14:51:28.423369+07'),
('5', NULL, 'Kittipong Phanich', 'user05@factory.test', 'planner', '2026-11-12 14:51:28.423369+07'),
('6', NULL, 'Nattapong Rungrueang', 'user06@factory.test', 'planner', '2026-11-12 14:51:28.423369+07'),
('7', NULL, 'Suda Chantara', 'user07@factory.test', 'planner', '2026-11-12 14:51:28.423369+07'),
('8', NULL, 'Malee Kaewmanee', 'user08@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('9', NULL, 'Pimchanok Thongdee', 'user09@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('10', NULL, 'Jirayu Srisuk', 'user10@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('11', NULL, 'Chaiwat Boonmee', 'user11@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('12', NULL, 'Ratchanee Wongsawat', 'user12@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('13', NULL, 'Thanawat Jaidee', 'user13@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('14', NULL, 'Orawan Saetang', 'user14@factory.test', 'inspector', '2026-11-12 14:51:28.423369+07'),
('15', NULL, 'Somchai Phanich', 'user15@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('16', NULL, 'Somsak Rungrueang', 'user16@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('17', NULL, 'Wichai Chantara', 'user17@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('18', NULL, 'Anan Kaewmanee', 'user18@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('19', NULL, 'Prasert Thongdee', 'user19@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('20', NULL, 'Kittipong Srisuk', 'user20@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('21', NULL, 'Nattapong Boonmee', 'user21@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('22', NULL, 'Suda Wongsawat', 'user22@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('23', NULL, 'Malee Jaidee', 'user23@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('24', NULL, 'Pimchanok Saetang', 'user24@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('25', NULL, 'Jirayu Phanich', 'user25@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('26', NULL, 'Chaiwat Rungrueang', 'user26@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('27', NULL, 'Ratchanee Chantara', 'user27@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('28', NULL, 'Thanawat Kaewmanee', 'user28@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('29', NULL, 'Orawan Thongdee', 'user29@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('30', NULL, 'Somchai Srisuk', 'user30@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('31', NULL, 'Somsak Boonmee', 'user31@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('32', NULL, 'Wichai Wongsawat', 'user32@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('33', NULL, 'Anan Jaidee', 'user33@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('34', NULL, 'Prasert Saetang', 'user34@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('35', NULL, 'Kittipong Phanich', 'user35@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('36', NULL, 'Nattapong Rungrueang', 'user36@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('37', NULL, 'Suda Chantara', 'user37@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('38', NULL, 'Malee Kaewmanee', 'user38@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('39', NULL, 'Pimchanok Thongdee', 'user39@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('40', NULL, 'Jirayu Srisuk', 'user40@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('41', NULL, 'Chaiwat Boonmee', 'user41@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('42', NULL, 'Ratchanee Wongsawat', 'user42@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('43', NULL, 'Thanawat Jaidee', 'user43@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('44', NULL, 'Orawan Saetang', 'user44@factory.test', 'operator', '2026-11-12 14:51:28.423369+07'),
('45', NULL, 'Somchai Phanich', 'user45@factory.test', 'viewer', '2026-11-12 14:51:28.423369+07');
SELECT setval(pg_get_serial_sequence('users','user_id'), (SELECT max(user_id) FROM users));

-- ---------- shifts : 3 แถว ----------
INSERT INTO shifts (shift_id, shift_name, start_time, end_time) OVERRIDING SYSTEM VALUE VALUES
('1', 'Morning', '06:00:00', '14:00:00'),
('2', 'Afternoon', '14:00:00', '22:00:00'),
('3', 'Night', '22:00:00', '06:00:00');
SELECT setval(pg_get_serial_sequence('shifts','shift_id'), (SELECT max(shift_id) FROM shifts));

-- ---------- operators : 30 แถว ----------
INSERT INTO operators (operator_id, user_id, shift_id, skill_level, hire_date) OVERRIDING SYSTEM VALUE VALUES
('1', '15', '2', 'Junior', '2015-04-08'),
('2', '16', '3', 'Junior', '2015-07-14'),
('3', '17', '1', 'Senior', '2015-10-19'),
('4', '18', '2', 'Senior', '2016-01-24'),
('5', '19', '3', 'Senior', '2016-04-30'),
('6', '20', '1', 'Lead', '2016-08-05'),
('7', '21', '2', 'Lead', '2016-11-10'),
('8', '22', '3', 'Lead', '2017-02-15'),
('9', '23', '1', 'Junior', '2017-05-23'),
('10', '24', '2', 'Junior', '2017-08-28'),
('11', '25', '3', 'Junior', '2017-12-03'),
('12', '26', '1', 'Senior', '2018-03-10'),
('13', '27', '2', 'Senior', '2018-06-15'),
('14', '28', '3', 'Senior', '2018-09-20'),
('15', '29', '1', 'Lead', '2018-12-26'),
('16', '30', '2', 'Lead', '2019-04-02'),
('17', '31', '3', 'Lead', '2019-07-08'),
('18', '32', '1', 'Junior', '2019-10-13'),
('19', '33', '2', 'Junior', '2020-01-18'),
('20', '34', '3', 'Junior', '2020-04-24'),
('21', '35', '1', 'Senior', '2020-07-30'),
('22', '36', '2', 'Senior', '2020-11-04'),
('23', '37', '3', 'Senior', '2021-02-09'),
('24', '38', '1', 'Lead', '2021-05-17'),
('25', '39', '2', 'Lead', '2021-08-22'),
('26', '40', '3', 'Lead', '2021-11-27'),
('27', '41', '1', 'Junior', '2022-03-04'),
('28', '42', '2', 'Junior', '2022-06-09'),
('29', '43', '3', 'Junior', '2022-09-14'),
('30', '44', '1', 'Senior', '2022-12-20');
SELECT setval(pg_get_serial_sequence('operators','operator_id'), (SELECT max(operator_id) FROM operators));

-- ---------- production_lines : 6 แถว ----------
INSERT INTO production_lines (line_id, line_name, location, status) OVERRIDING SYSTEM VALUE VALUES
('1', 'Line A - Machining', 'Building 1', 'active'),
('2', 'Line B - Milling', 'Building 1', 'active'),
('3', 'Line C - Injection Molding', 'Building 2', 'active'),
('4', 'Line D - Pressing', 'Building 2', 'active'),
('5', 'Line E - Robotic Assembly', 'Building 3', 'active'),
('6', 'Line F - Packaging', 'Building 3', 'active');
SELECT setval(pg_get_serial_sequence('production_lines','line_id'), (SELECT max(line_id) FROM production_lines));

-- ---------- machines : 30 แถว ----------
INSERT INTO machines (machine_id, machine_code, machine_name, machine_type, manufacturer, install_year, line_id, status, downtime_cost_per_hour) OVERRIDING SYSTEM VALUE VALUES
('1', 'MC-001', 'CNC Lathe 01', 'CNC Lathe', 'Siemens', '2013', '1', 'running', '4500.00'),
('2', 'MC-002', 'CNC Milling 02', 'CNC Milling', 'Mitsubishi', '2014', '2', 'running', '6000.00'),
('3', 'MC-003', 'Injection Molder 03', 'Injection Molder', 'Haas', '2015', '3', 'running', '7500.00'),
('4', 'MC-004', 'Hydraulic Press 04', 'Hydraulic Press', 'ABB', '2016', '4', 'running', '9000.00'),
('5', 'MC-005', 'Robot Arm 05', 'Robot Arm', 'Fanuc', '2017', '5', 'running', '10500.00'),
('6', 'MC-006', 'Conveyor 06', 'Conveyor', 'Siemens', '2018', '6', 'running', '12000.00'),
('7', 'MC-007', 'CNC Lathe 07', 'CNC Lathe', 'Mitsubishi', '2019', '1', 'running', '13500.00'),
('8', 'MC-008', 'CNC Milling 08', 'CNC Milling', 'Haas', '2020', '2', 'running', '3000.00'),
('9', 'MC-009', 'Injection Molder 09', 'Injection Molder', 'ABB', '2021', '3', 'running', '4500.00'),
('10', 'MC-010', 'Hydraulic Press 10', 'Hydraulic Press', 'Fanuc', '2022', '4', 'idle', '6000.00'),
('11', 'MC-011', 'Robot Arm 11', 'Robot Arm', 'Siemens', '2023', '5', 'running', '7500.00'),
('12', 'MC-012', 'Conveyor 12', 'Conveyor', 'Mitsubishi', '2012', '6', 'running', '9000.00'),
('13', 'MC-013', 'CNC Lathe 13', 'CNC Lathe', 'Haas', '2013', '1', 'stopped', '10500.00'),
('14', 'MC-014', 'CNC Milling 14', 'CNC Milling', 'ABB', '2014', '2', 'running', '12000.00'),
('15', 'MC-015', 'Injection Molder 15', 'Injection Molder', 'Fanuc', '2015', '3', 'running', '13500.00'),
('16', 'MC-016', 'Hydraulic Press 16', 'Hydraulic Press', 'Siemens', '2016', '4', 'running', '3000.00'),
('17', 'MC-017', 'Robot Arm 17', 'Robot Arm', 'Mitsubishi', '2017', '5', 'running', '4500.00'),
('18', 'MC-018', 'Conveyor 18', 'Conveyor', 'Haas', '2018', '6', 'running', '6000.00'),
('19', 'MC-019', 'CNC Lathe 19', 'CNC Lathe', 'ABB', '2019', '1', 'running', '7500.00'),
('20', 'MC-020', 'CNC Milling 20', 'CNC Milling', 'Fanuc', '2020', '2', 'idle', '9000.00'),
('21', 'MC-021', 'Injection Molder 21', 'Injection Molder', 'Siemens', '2021', '3', 'running', '10500.00'),
('22', 'MC-022', 'Hydraulic Press 22', 'Hydraulic Press', 'Mitsubishi', '2022', '4', 'running', '12000.00'),
('23', 'MC-023', 'Robot Arm 23', 'Robot Arm', 'Haas', '2023', '5', 'running', '13500.00'),
('24', 'MC-024', 'Conveyor 24', 'Conveyor', 'ABB', '2012', '6', 'running', '3000.00'),
('25', 'MC-025', 'CNC Lathe 25', 'CNC Lathe', 'Fanuc', '2013', '1', 'running', '4500.00'),
('26', 'MC-026', 'CNC Milling 26', 'CNC Milling', 'Siemens', '2014', '2', 'stopped', '6000.00'),
('27', 'MC-027', 'Injection Molder 27', 'Injection Molder', 'Mitsubishi', '2015', '3', 'running', '7500.00'),
('28', 'MC-028', 'Hydraulic Press 28', 'Hydraulic Press', 'Haas', '2016', '4', 'running', '9000.00'),
('29', 'MC-029', 'Robot Arm 29', 'Robot Arm', 'ABB', '2017', '5', 'running', '10500.00'),
('30', 'MC-030', 'Conveyor 30', 'Conveyor', 'Fanuc', '2018', '6', 'idle', '12000.00');
SELECT setval(pg_get_serial_sequence('machines','machine_id'), (SELECT max(machine_id) FROM machines));

-- ---------- customers : 30 แถว ----------
INSERT INTO customers (customer_id, customer_name, email, province) OVERRIDING SYSTEM VALUE VALUES
('1', 'Thai Electronics Co., Ltd.', 'contact1@customer.test', 'Samut Prakan'),
('2', 'Bangkok Machinery Co., Ltd.', 'contact2@customer.test', 'Chonburi'),
('3', 'Eastern Plastics Co., Ltd.', 'contact3@customer.test', 'Rayong'),
('4', 'Royal Metalworks Co., Ltd.', 'contact4@customer.test', 'Pathum Thani'),
('5', 'Golden Industries Co., Ltd.', 'contact5@customer.test', 'Ayutthaya'),
('6', 'Asia Auto Parts Co., Ltd.', 'contact6@customer.test', 'Nonthaburi'),
('7', 'Pacific Electronics Co., Ltd.', 'contact7@customer.test', 'Chachoengsao'),
('8', 'Central Machinery Co., Ltd.', 'contact8@customer.test', 'Bangkok'),
('9', 'Northern Plastics Co., Ltd.', 'contact9@customer.test', 'Samut Prakan'),
('10', 'Siam Metalworks Co., Ltd.', 'contact10@customer.test', 'Chonburi'),
('11', 'Thai Industries Co., Ltd.', 'contact11@customer.test', 'Rayong'),
('12', 'Bangkok Auto Parts Co., Ltd.', 'contact12@customer.test', 'Pathum Thani'),
('13', 'Eastern Electronics Co., Ltd.', 'contact13@customer.test', 'Ayutthaya'),
('14', 'Royal Machinery Co., Ltd.', 'contact14@customer.test', 'Nonthaburi'),
('15', 'Golden Plastics Co., Ltd.', 'contact15@customer.test', 'Chachoengsao'),
('16', 'Asia Metalworks Co., Ltd.', 'contact16@customer.test', 'Bangkok'),
('17', 'Pacific Industries Co., Ltd.', 'contact17@customer.test', 'Samut Prakan'),
('18', 'Central Auto Parts Co., Ltd.', 'contact18@customer.test', 'Chonburi'),
('19', 'Northern Electronics Co., Ltd.', 'contact19@customer.test', 'Rayong'),
('20', 'Siam Machinery Co., Ltd.', 'contact20@customer.test', 'Pathum Thani'),
('21', 'Thai Plastics Co., Ltd.', 'contact21@customer.test', 'Ayutthaya'),
('22', 'Bangkok Metalworks Co., Ltd.', 'contact22@customer.test', 'Nonthaburi'),
('23', 'Eastern Industries Co., Ltd.', 'contact23@customer.test', 'Chachoengsao'),
('24', 'Royal Auto Parts Co., Ltd.', 'contact24@customer.test', 'Bangkok'),
('25', 'Golden Electronics Co., Ltd.', 'contact25@customer.test', 'Samut Prakan'),
('26', 'Asia Machinery Co., Ltd.', 'contact26@customer.test', 'Chonburi'),
('27', 'Pacific Plastics Co., Ltd.', 'contact27@customer.test', 'Rayong'),
('28', 'Central Metalworks Co., Ltd.', 'contact28@customer.test', 'Pathum Thani'),
('29', 'Northern Industries Co., Ltd.', 'contact29@customer.test', 'Ayutthaya'),
('30', 'Siam Auto Parts Co., Ltd.', 'contact30@customer.test', 'Nonthaburi');
SELECT setval(pg_get_serial_sequence('customers','customer_id'), (SELECT max(customer_id) FROM customers));

-- ---------- products : 30 แถว ----------
INSERT INTO products (product_id, product_code, product_name, unit_cost, unit_price, std_cycle_time_sec) OVERRIDING SYSTEM VALUE VALUES
('1', 'PRD-001', 'Gear Shaft Model 1', '358.77', '502.28', '30'),
('2', 'PRD-002', 'Plastic Cap Model 2', '25.67', '35.94', '40'),
('3', 'PRD-003', 'Steel Bracket Model 3', '109.26', '152.96', '50'),
('4', 'PRD-004', 'Pulley Model 4', '169.10', '236.74', '60'),
('5', 'PRD-005', 'Flange Model 5', '368.02', '515.23', '70'),
('6', 'PRD-006', 'Bearing Housing Model 6', '202.23', '283.12', '80'),
('7', 'PRD-007', 'Gear Shaft Model 7', '45.69', '63.97', '90'),
('8', 'PRD-008', 'Plastic Cap Model 8', '355.13', '497.18', '100'),
('9', 'PRD-009', 'Steel Bracket Model 9', '191.60', '268.24', '110'),
('10', 'PRD-010', 'Pulley Model 10', '111.44', '156.02', '20'),
('11', 'PRD-011', 'Flange Model 11', '204.94', '286.92', '30'),
('12', 'PRD-012', 'Bearing Housing Model 12', '347.14', '486.00', '40'),
('13', 'PRD-013', 'Gear Shaft Model 13', '190.59', '266.83', '50'),
('14', 'PRD-014', 'Plastic Cap Model 14', '283.22', '396.51', '60'),
('15', 'PRD-015', 'Steel Bracket Model 15', '272.03', '380.84', '70'),
('16', 'PRD-016', 'Pulley Model 16', '225.26', '315.36', '80'),
('17', 'PRD-017', 'Flange Model 17', '90.68', '126.95', '90'),
('18', 'PRD-018', 'Bearing Housing Model 18', '128.18', '179.45', '100'),
('19', 'PRD-019', 'Gear Shaft Model 19', '143.13', '200.38', '110'),
('20', 'PRD-020', 'Plastic Cap Model 20', '451.10', '631.54', '20'),
('21', 'PRD-021', 'Steel Bracket Model 21', '292.64', '409.70', '30'),
('22', 'PRD-022', 'Pulley Model 22', '115.66', '161.92', '40'),
('23', 'PRD-023', 'Flange Model 23', '260.42', '364.59', '50'),
('24', 'PRD-024', 'Bearing Housing Model 24', '328.28', '459.59', '60'),
('25', 'PRD-025', 'Gear Shaft Model 25', '30.61', '42.85', '70'),
('26', 'PRD-026', 'Plastic Cap Model 26', '372.13', '520.98', '80'),
('27', 'PRD-027', 'Steel Bracket Model 27', '149.02', '208.63', '90'),
('28', 'PRD-028', 'Pulley Model 28', '328.67', '460.14', '100'),
('29', 'PRD-029', 'Flange Model 29', '441.76', '618.46', '110'),
('30', 'PRD-030', 'Bearing Housing Model 30', '104.60', '146.44', '20');
SELECT setval(pg_get_serial_sequence('products','product_id'), (SELECT max(product_id) FROM products));

-- ---------- production_orders : 60 แถว ----------
INSERT INTO production_orders (order_id, customer_id, product_id, line_id, planner_id, planned_qty, due_date, status, created_at) OVERRIDING SYSTEM VALUE VALUES
('1', '12', '8', '1', '4', '1000', '2026-07-09', 'completed', '2026-06-25 00:00:00+07'),
('2', '23', '15', '2', '5', '1500', '2026-07-11', 'completed', '2026-06-27 00:00:00+07'),
('3', '4', '22', '3', '6', '2500', '2026-07-13', 'completed', '2026-06-29 00:00:00+07'),
('4', '15', '29', '4', '7', '1100', '2026-07-15', 'completed', '2026-07-01 00:00:00+07'),
('5', '26', '6', '5', '3', '1200', '2026-07-17', 'completed', '2026-07-03 00:00:00+07'),
('6', '7', '13', '6', '4', '2000', '2026-07-19', 'completed', '2026-07-05 00:00:00+07'),
('7', '18', '20', '1', '5', '6500', '2026-07-21', 'completed', '2026-07-07 00:00:00+07'),
('8', '29', '27', '2', '6', '1000', '2026-07-23', 'completed', '2026-07-09 00:00:00+07'),
('9', '10', '4', '3', '7', '1900', '2026-07-25', 'completed', '2026-07-11 00:00:00+07'),
('10', '21', '11', '4', '3', '3100', '2026-07-27', 'completed', '2026-07-13 00:00:00+07'),
('11', '2', '18', '5', '4', '1100', '2026-07-29', 'completed', '2026-07-15 00:00:00+07'),
('12', '13', '25', '6', '5', '1300', '2026-07-31', 'completed', '2026-07-17 00:00:00+07'),
('13', '24', '2', '1', '6', '2000', '2026-08-02', 'completed', '2026-07-19 00:00:00+07'),
('14', '5', '9', '2', '7', '1100', '2026-08-04', 'completed', '2026-07-21 00:00:00+07'),
('15', '16', '16', '3', '3', '1200', '2026-08-06', 'completed', '2026-07-23 00:00:00+07'),
('16', '27', '23', '4', '4', '2200', '2026-08-08', 'completed', '2026-07-25 00:00:00+07'),
('17', '8', '30', '5', '5', '5400', '2026-08-10', 'completed', '2026-07-27 00:00:00+07'),
('18', '19', '7', '6', '6', '1300', '2026-08-12', 'completed', '2026-07-29 00:00:00+07'),
('19', '30', '14', '1', '7', '2100', '2026-08-14', 'completed', '2026-07-31 00:00:00+07'),
('20', '11', '21', '2', '3', '3000', '2026-08-16', 'completed', '2026-08-02 00:00:00+07'),
('21', '22', '28', '3', '4', '900', '2026-08-18', 'completed', '2026-08-04 00:00:00+07'),
('22', '3', '5', '4', '5', '1600', '2026-08-20', 'completed', '2026-08-06 00:00:00+07'),
('23', '14', '12', '5', '6', '2600', '2026-08-22', 'completed', '2026-08-08 00:00:00+07'),
('24', '25', '19', '6', '7', '1000', '2026-08-24', 'completed', '2026-08-10 00:00:00+07'),
('25', '6', '26', '1', '3', '1300', '2026-08-26', 'completed', '2026-08-12 00:00:00+07'),
('26', '17', '3', '2', '4', '2300', '2026-08-28', 'completed', '2026-08-14 00:00:00+07'),
('27', '28', '10', '3', '5', '5400', '2026-08-30', 'completed', '2026-08-16 00:00:00+07'),
('28', '9', '17', '4', '6', '1200', '2026-09-01', 'completed', '2026-08-18 00:00:00+07'),
('29', '20', '24', '5', '7', '1700', '2026-09-03', 'completed', '2026-08-20 00:00:00+07'),
('30', '1', '1', '6', '3', '3200', '2026-09-05', 'completed', '2026-08-22 00:00:00+07'),
('31', '12', '8', '1', '4', '1100', '2026-09-07', 'completed', '2026-08-24 00:00:00+07'),
('32', '23', '15', '2', '5', '1500', '2026-09-09', 'completed', '2026-08-26 00:00:00+07'),
('33', '4', '22', '3', '6', '3300', '2026-09-11', 'completed', '2026-08-28 00:00:00+07'),
('34', '15', '29', '4', '7', '1100', '2026-09-13', 'completed', '2026-08-30 00:00:00+07'),
('35', '26', '6', '5', '3', '1500', '2026-09-15', 'completed', '2026-09-01 00:00:00+07'),
('36', '7', '13', '6', '4', '2100', '2026-09-17', 'completed', '2026-09-03 00:00:00+07'),
('37', '18', '20', '1', '5', '5000', '2026-09-19', 'completed', '2026-09-05 00:00:00+07'),
('38', '29', '27', '2', '6', '1200', '2026-09-21', 'completed', '2026-09-07 00:00:00+07'),
('39', '10', '4', '3', '7', '1700', '2026-09-23', 'completed', '2026-09-09 00:00:00+07'),
('40', '21', '11', '4', '3', '3900', '2026-09-25', 'completed', '2026-09-11 00:00:00+07'),
('41', '2', '18', '5', '4', '1000', '2026-09-27', 'completed', '2026-09-13 00:00:00+07'),
('42', '13', '25', '6', '5', '1700', '2026-09-29', 'completed', '2026-09-15 00:00:00+07'),
('43', '24', '2', '1', '6', '2600', '2026-10-01', 'completed', '2026-09-17 00:00:00+07'),
('44', '5', '9', '2', '7', '900', '2026-10-03', 'completed', '2026-09-19 00:00:00+07'),
('45', '16', '16', '3', '3', '1200', '2026-10-05', 'completed', '2026-09-21 00:00:00+07'),
('46', '27', '23', '4', '4', '2300', '2026-10-07', 'completed', '2026-09-23 00:00:00+07'),
('47', '8', '30', '5', '5', '4900', '2026-10-09', 'completed', '2026-09-25 00:00:00+07'),
('48', '19', '7', '6', '6', '1200', '2026-10-11', 'completed', '2026-09-27 00:00:00+07'),
('49', '30', '14', '1', '7', '1700', '2026-10-13', 'completed', '2026-09-29 00:00:00+07'),
('50', '11', '21', '2', '3', '3200', '2026-10-15', 'completed', '2026-10-01 00:00:00+07'),
('51', '22', '28', '3', '4', '1200', '2026-10-17', 'completed', '2026-10-03 00:00:00+07'),
('52', '3', '5', '4', '5', '1400', '2026-10-19', 'completed', '2026-10-05 00:00:00+07'),
('53', '14', '12', '5', '6', '2700', '2026-10-21', 'completed', '2026-10-07 00:00:00+07'),
('54', '25', '19', '6', '7', '800', '2026-10-23', 'completed', '2026-10-09 00:00:00+07'),
('55', '6', '26', '1', '3', '1200', '2026-10-25', 'completed', '2026-10-11 00:00:00+07'),
('56', '17', '3', '2', '4', '1900', '2026-10-27', 'in_progress', '2026-10-13 00:00:00+07'),
('57', '28', '10', '3', '5', '5400', '2026-10-29', 'in_progress', '2026-10-15 00:00:00+07'),
('58', '9', '17', '4', '6', '1300', '2026-10-31', 'in_progress', '2026-10-17 00:00:00+07'),
('59', '20', '24', '5', '7', '1600', '2026-11-02', 'in_progress', '2026-10-19 00:00:00+07'),
('60', '1', '1', '6', '3', '3700', '2026-11-04', 'in_progress', '2026-10-21 00:00:00+07');
SELECT setval(pg_get_serial_sequence('production_orders','order_id'), (SELECT max(order_id) FROM production_orders));

-- ---------- production_runs : 300 แถว ----------
INSERT INTO production_runs (run_id, order_id, machine_id, operator_id, start_time, end_time, target_qty, produced_qty) OVERRIDING SYSTEM VALUE VALUES
('1', '1', '1', '22', '2026-06-27 14:00:00+07', '2026-06-27 18:00:00+07', '144', '118'),
('2', '2', '14', '23', '2026-07-06 22:00:00+07', '2026-07-07 06:00:00+07', '411', '297'),
('3', '3', '27', '19', '2026-07-03 14:00:00+07', '2026-07-03 22:00:00+07', '720', '605'),
('4', '4', '4', '22', '2026-07-11 14:00:00+07', '2026-07-11 22:00:00+07', '262', '230'),
('5', '5', '11', '18', '2026-07-16 06:00:00+07', '2026-07-16 10:00:00+07', '180', '171'),
('6', '6', '12', '7', '2026-07-14 14:00:00+07', '2026-07-14 19:00:00+07', '360', '312'),
('7', '7', '25', '7', '2026-07-19 14:00:00+07', '2026-07-19 21:00:00+07', '1260', '893'),
('8', '8', '2', '13', '2026-07-21 14:00:00+07', '2026-07-21 19:00:00+07', '200', '173'),
('9', '9', '27', '3', '2026-07-23 06:00:00+07', '2026-07-23 12:00:00+07', '360', '295'),
('10', '10', '10', '19', '2026-07-22 14:00:00+07', '2026-07-22 18:00:00+07', '480', '456'),
('11', '11', '29', '6', '2026-07-19 06:00:00+07', '2026-07-19 11:00:00+07', '180', '151'),
('12', '12', '6', '12', '2026-07-27 06:00:00+07', '2026-07-27 13:00:00+07', '360', '290'),
('13', '13', '1', '10', '2026-07-21 14:00:00+07', '2026-07-21 18:00:00+07', '360', '253'),
('14', '14', '8', '17', '2026-07-25 22:00:00+07', '2026-07-26 05:00:00+07', '229', '214'),
('15', '15', '9', '6', '2026-08-02 06:00:00+07', '2026-08-02 13:00:00+07', '315', '298'),
('16', '16', '4', '9', '2026-08-03 06:00:00+07', '2026-08-03 11:00:00+07', '360', '315'),
('17', '17', '17', '28', '2026-08-01 14:00:00+07', '2026-08-01 20:00:00+07', '1080', '770'),
('18', '18', '6', '12', '2026-08-10 06:00:00+07', '2026-08-10 13:00:00+07', '280', '244'),
('19', '19', '1', '21', '2026-08-07 06:00:00+07', '2026-08-07 14:00:00+07', '480', '405'),
('20', '20', '20', '4', '2026-08-11 14:00:00+07', '2026-08-11 19:00:00+07', '600', '499'),
('21', '21', '27', '10', '2026-08-07 14:00:00+07', '2026-08-07 19:00:00+07', '180', '130'),
('22', '22', '28', '9', '2026-08-18 06:00:00+07', '2026-08-18 11:00:00+07', '257', '193'),
('23', '23', '23', '28', '2026-08-08 14:00:00+07', '2026-08-08 20:00:00+07', '540', '470'),
('24', '24', '30', '20', '2026-08-13 22:00:00+07', '2026-08-14 04:00:00+07', '196', '160'),
('25', '25', '13', '12', '2026-08-16 06:00:00+07', '2026-08-16 12:00:00+07', '270', '256'),
('26', '26', '20', '2', '2026-08-16 22:00:00+07', '2026-08-17 03:00:00+07', '360', '275'),
('27', '27', '21', '20', '2026-08-24 22:00:00+07', '2026-08-25 03:00:00+07', '900', '796'),
('28', '28', '4', '17', '2026-08-30 22:00:00+07', '2026-08-31 05:00:00+07', '280', '254'),
('29', '29', '17', '13', '2026-08-23 14:00:00+07', '2026-08-23 21:00:00+07', '420', '310'),
('30', '30', '12', '9', '2026-08-27 06:00:00+07', '2026-08-27 14:00:00+07', '960', '724'),
('31', '31', '7', '17', '2026-08-30 22:00:00+07', '2026-08-31 03:00:00+07', '180', '160'),
('32', '32', '2', '16', '2026-08-29 14:00:00+07', '2026-08-29 19:00:00+07', '257', '231'),
('33', '33', '15', '18', '2026-08-28 06:00:00+07', '2026-08-28 14:00:00+07', '720', '637'),
('34', '34', '16', '3', '2026-09-03 06:00:00+07', '2026-09-03 13:00:00+07', '229', '198'),
('35', '35', '23', '5', '2026-09-10 22:00:00+07', '2026-09-11 03:00:00+07', '225', '201'),
('36', '36', '30', '12', '2026-09-07 06:00:00+07', '2026-09-07 10:00:00+07', '288', '274'),
('37', '37', '1', '14', '2026-09-06 22:00:00+07', '2026-09-07 04:00:00+07', '1080', '938'),
('38', '38', '26', '22', '2026-09-13 14:00:00+07', '2026-09-13 19:00:00+07', '200', '137'),
('39', '39', '9', '22', '2026-09-18 14:00:00+07', '2026-09-18 21:00:00+07', '420', '313'),
('40', '40', '10', '12', '2026-09-11 06:00:00+07', '2026-09-11 11:00:00+07', '600', '523'),
('41', '41', '11', '28', '2026-09-19 14:00:00+07', '2026-09-19 18:00:00+07', '144', '122'),
('42', '42', '24', '29', '2026-09-15 22:00:00+07', '2026-09-16 05:00:00+07', '360', '306'),
('43', '43', '7', '21', '2026-09-28 06:00:00+07', '2026-09-28 13:00:00+07', '630', '550'),
('44', '44', '20', '30', '2026-09-29 06:00:00+07', '2026-09-29 14:00:00+07', '262', '212'),
('45', '45', '3', '9', '2026-10-03 06:00:00+07', '2026-10-03 10:00:00+07', '180', '114'),
('46', '46', '22', '7', '2026-09-28 14:00:00+07', '2026-09-28 20:00:00+07', '432', '409'),
('47', '47', '11', '3', '2026-09-30 06:00:00+07', '2026-09-30 10:00:00+07', '720', '718'),
('48', '48', '18', '15', '2026-10-07 06:00:00+07', '2026-10-07 13:00:00+07', '280', '189'),
('49', '49', '7', '13', '2026-09-30 14:00:00+07', '2026-09-30 20:00:00+07', '360', '299'),
('50', '50', '2', '15', '2026-10-03 06:00:00+07', '2026-10-03 11:00:00+07', '600', '471'),
('51', '51', '27', '22', '2026-10-14 14:00:00+07', '2026-10-14 20:00:00+07', '216', '168'),
('52', '52', '28', '29', '2026-10-11 22:00:00+07', '2026-10-12 02:00:00+07', '206', '187'),
('53', '53', '29', '8', '2026-10-09 22:00:00+07', '2026-10-10 06:00:00+07', '720', '538'),
('54', '54', '30', '3', '2026-10-14 06:00:00+07', '2026-10-14 10:00:00+07', '131', '109'),
('55', '55', '1', '16', '2026-10-21 14:00:00+07', '2026-10-21 20:00:00+07', '270', '248'),
('56', '56', '8', '11', '2026-10-19 22:00:00+07', '2026-10-20 02:00:00+07', '288', '270'),
('57', '57', '21', '20', '2026-10-22 22:00:00+07', '2026-10-23 04:00:00+07', '1080', '998'),
('58', '58', '10', '15', '2026-10-21 06:00:00+07', '2026-10-21 12:00:00+07', '240', '234'),
('59', '59', '17', '9', '2026-10-21 06:00:00+07', '2026-10-21 12:00:00+07', '360', '335'),
('60', '60', '24', '16', '2026-10-29 14:00:00+07', '2026-10-29 19:00:00+07', '600', '421'),
('61', '1', '25', '28', '2026-07-07 14:00:00+07', '2026-07-07 21:00:00+07', '252', '204'),
('62', '2', '2', '12', '2026-07-02 06:00:00+07', '2026-07-02 11:00:00+07', '257', '223'),
('63', '3', '9', '8', '2026-07-09 22:00:00+07', '2026-07-10 05:00:00+07', '630', '521'),
('64', '4', '28', '26', '2026-07-14 22:00:00+07', '2026-07-15 03:00:00+07', '164', '151'),
('65', '5', '17', '1', '2026-07-08 14:00:00+07', '2026-07-08 21:00:00+07', '315', '276'),
('66', '6', '18', '20', '2026-07-12 22:00:00+07', '2026-07-13 03:00:00+07', '360', '328'),
('67', '7', '1', '25', '2026-07-19 14:00:00+07', '2026-07-19 20:00:00+07', '1080', '901'),
('68', '8', '2', '3', '2026-07-18 06:00:00+07', '2026-07-18 13:00:00+07', '280', '244'),
('69', '9', '15', '15', '2026-07-12 06:00:00+07', '2026-07-12 13:00:00+07', '420', '362'),
('70', '10', '16', '18', '2026-07-22 06:00:00+07', '2026-07-22 10:00:00+07', '480', '384'),
('71', '11', '11', '17', '2026-07-22 22:00:00+07', '2026-07-23 05:00:00+07', '252', '226'),
('72', '12', '18', '4', '2026-07-19 14:00:00+07', '2026-07-19 20:00:00+07', '309', '278'),
('73', '13', '7', '8', '2026-08-01 22:00:00+07', '2026-08-02 03:00:00+07', '450', '383'),
('74', '14', '14', '26', '2026-08-02 22:00:00+07', '2026-08-03 02:00:00+07', '131', '74'),
('75', '15', '9', '21', '2026-07-26 06:00:00+07', '2026-07-26 12:00:00+07', '270', '196'),
('76', '16', '28', '30', '2026-07-27 06:00:00+07', '2026-07-27 14:00:00+07', '576', '460'),
('77', '17', '5', '12', '2026-08-04 06:00:00+07', '2026-08-04 13:00:00+07', '1260', '1125'),
('78', '18', '6', '20', '2026-08-06 22:00:00+07', '2026-08-07 04:00:00+07', '240', '195'),
('79', '19', '1', '7', '2026-08-04 14:00:00+07', '2026-08-04 21:00:00+07', '420', '306'),
('80', '20', '8', '20', '2026-08-03 22:00:00+07', '2026-08-04 03:00:00+07', '600', '494'),
('81', '21', '15', '5', '2026-08-08 22:00:00+07', '2026-08-09 04:00:00+07', '216', '190'),
('82', '22', '22', '19', '2026-08-17 14:00:00+07', '2026-08-17 22:00:00+07', '411', '318'),
('83', '23', '11', '6', '2026-08-13 06:00:00+07', '2026-08-13 11:00:00+07', '450', '424'),
('84', '24', '18', '1', '2026-08-17 14:00:00+07', '2026-08-17 22:00:00+07', '262', '222'),
('85', '25', '19', '28', '2026-08-16 14:00:00+07', '2026-08-16 19:00:00+07', '225', '190'),
('86', '26', '26', '20', '2026-08-16 22:00:00+07', '2026-08-17 04:00:00+07', '432', '271'),
('87', '27', '9', '3', '2026-08-22 06:00:00+07', '2026-08-22 11:00:00+07', '900', '665'),
('88', '28', '28', '18', '2026-08-23 06:00:00+07', '2026-08-23 11:00:00+07', '200', '161'),
('89', '29', '11', '9', '2026-08-30 06:00:00+07', '2026-08-30 12:00:00+07', '360', '350'),
('90', '30', '30', '12', '2026-09-01 06:00:00+07', '2026-09-01 12:00:00+07', '720', '663'),
('91', '31', '7', '21', '2026-09-02 06:00:00+07', '2026-09-02 12:00:00+07', '216', '211'),
('92', '32', '20', '24', '2026-09-06 06:00:00+07', '2026-09-06 13:00:00+07', '360', '347'),
('93', '33', '27', '2', '2026-09-01 22:00:00+07', '2026-09-02 03:00:00+07', '450', '410'),
('94', '34', '28', '8', '2026-09-10 22:00:00+07', '2026-09-11 04:00:00+07', '196', '133'),
('95', '35', '5', '13', '2026-09-03 14:00:00+07', '2026-09-03 20:00:00+07', '270', '236'),
('96', '36', '30', '28', '2026-09-06 14:00:00+07', '2026-09-06 21:00:00+07', '504', '479'),
('97', '37', '1', '8', '2026-09-08 22:00:00+07', '2026-09-09 05:00:00+07', '1260', '1170'),
('98', '38', '14', '30', '2026-09-10 06:00:00+07', '2026-09-10 12:00:00+07', '240', '189'),
('99', '39', '27', '27', '2026-09-10 06:00:00+07', '2026-09-10 12:00:00+07', '360', '242'),
('100', '40', '4', '14', '2026-09-18 22:00:00+07', '2026-09-19 06:00:00+07', '960', '868');
INSERT INTO production_runs (run_id, order_id, machine_id, operator_id, start_time, end_time, target_qty, produced_qty) OVERRIDING SYSTEM VALUE VALUES
('101', '41', '11', '25', '2026-09-16 14:00:00+07', '2026-09-16 20:00:00+07', '216', '174'),
('102', '42', '30', '8', '2026-09-20 22:00:00+07', '2026-09-21 05:00:00+07', '360', '296'),
('103', '43', '13', '8', '2026-09-24 22:00:00+07', '2026-09-25 03:00:00+07', '450', '403'),
('104', '44', '26', '10', '2026-09-28 14:00:00+07', '2026-09-28 18:00:00+07', '131', '111'),
('105', '45', '27', '10', '2026-10-01 14:00:00+07', '2026-10-01 20:00:00+07', '270', '209'),
('106', '46', '28', '26', '2026-09-25 22:00:00+07', '2026-09-26 05:00:00+07', '504', '429'),
('107', '47', '23', '21', '2026-09-28 06:00:00+07', '2026-09-28 10:00:00+07', '720', '595'),
('108', '48', '30', '22', '2026-10-01 14:00:00+07', '2026-10-01 18:00:00+07', '160', '147'),
('109', '49', '19', '27', '2026-10-09 06:00:00+07', '2026-10-09 14:00:00+07', '480', '467'),
('110', '50', '8', '22', '2026-10-02 14:00:00+07', '2026-10-02 18:00:00+07', '480', '386'),
('111', '51', '27', '15', '2026-10-04 06:00:00+07', '2026-10-04 14:00:00+07', '288', '280'),
('112', '52', '4', '6', '2026-10-15 06:00:00+07', '2026-10-15 12:00:00+07', '309', '262'),
('113', '53', '5', '12', '2026-10-08 06:00:00+07', '2026-10-08 11:00:00+07', '450', '334'),
('114', '54', '24', '29', '2026-10-19 22:00:00+07', '2026-10-20 02:00:00+07', '131', '118'),
('115', '55', '13', '4', '2026-10-17 14:00:00+07', '2026-10-17 19:00:00+07', '225', '195'),
('116', '56', '8', '21', '2026-10-25 06:00:00+07', '2026-10-25 12:00:00+07', '432', '386'),
('117', '57', '3', '16', '2026-10-22 14:00:00+07', '2026-10-22 19:00:00+07', '900', '636'),
('118', '58', '28', '22', '2026-10-24 14:00:00+07', '2026-10-24 22:00:00+07', '320', '281'),
('119', '59', '17', '18', '2026-10-28 06:00:00+07', '2026-10-28 12:00:00+07', '360', '234'),
('120', '60', '18', '17', '2026-10-30 22:00:00+07', '2026-10-31 05:00:00+07', '840', '645'),
('121', '1', '19', '6', '2026-07-03 06:00:00+07', '2026-07-03 14:00:00+07', '288', '218'),
('122', '2', '2', '22', '2026-07-09 14:00:00+07', '2026-07-09 19:00:00+07', '257', '230'),
('123', '3', '9', '5', '2026-07-04 22:00:00+07', '2026-07-05 03:00:00+07', '450', '401'),
('124', '4', '16', '8', '2026-07-07 22:00:00+07', '2026-07-08 04:00:00+07', '196', '166'),
('125', '5', '29', '22', '2026-07-08 14:00:00+07', '2026-07-08 20:00:00+07', '270', '207'),
('126', '6', '6', '24', '2026-07-14 06:00:00+07', '2026-07-14 13:00:00+07', '504', '485'),
('127', '7', '25', '13', '2026-07-13 14:00:00+07', '2026-07-13 22:00:00+07', '1440', '1349'),
('128', '8', '26', '29', '2026-07-10 22:00:00+07', '2026-07-11 02:00:00+07', '160', '138'),
('129', '9', '15', '3', '2026-07-15 06:00:00+07', '2026-07-15 12:00:00+07', '360', '243'),
('130', '10', '28', '20', '2026-07-25 22:00:00+07', '2026-07-26 04:00:00+07', '720', '634'),
('131', '11', '11', '3', '2026-07-24 06:00:00+07', '2026-07-24 12:00:00+07', '216', '189'),
('132', '12', '12', '18', '2026-07-24 06:00:00+07', '2026-07-24 10:00:00+07', '206', '179'),
('133', '13', '7', '21', '2026-07-21 06:00:00+07', '2026-07-21 11:00:00+07', '450', '383'),
('134', '14', '14', '30', '2026-07-31 06:00:00+07', '2026-07-31 13:00:00+07', '229', '186'),
('135', '15', '27', '26', '2026-07-24 22:00:00+07', '2026-07-25 03:00:00+07', '225', '177'),
('136', '16', '22', '4', '2026-08-02 14:00:00+07', '2026-08-02 20:00:00+07', '432', '383'),
('137', '17', '17', '12', '2026-07-28 06:00:00+07', '2026-07-28 12:00:00+07', '1080', '937'),
('138', '18', '12', '21', '2026-08-07 06:00:00+07', '2026-08-07 13:00:00+07', '280', '236'),
('139', '19', '13', '14', '2026-08-02 22:00:00+07', '2026-08-03 04:00:00+07', '360', '304'),
('140', '20', '2', '15', '2026-08-11 06:00:00+07', '2026-08-11 11:00:00+07', '600', '600'),
('141', '21', '15', '3', '2026-08-09 06:00:00+07', '2026-08-09 11:00:00+07', '180', '171'),
('142', '22', '28', '21', '2026-08-09 06:00:00+07', '2026-08-09 10:00:00+07', '206', '170'),
('143', '23', '17', '29', '2026-08-15 22:00:00+07', '2026-08-16 03:00:00+07', '450', '410'),
('144', '24', '24', '7', '2026-08-13 14:00:00+07', '2026-08-13 19:00:00+07', '164', '143'),
('145', '25', '1', '24', '2026-08-20 06:00:00+07', '2026-08-20 14:00:00+07', '360', '330'),
('146', '26', '2', '21', '2026-08-18 06:00:00+07', '2026-08-18 14:00:00+07', '576', '564'),
('147', '27', '21', '18', '2026-08-27 06:00:00+07', '2026-08-27 13:00:00+07', '1260', '1138'),
('148', '28', '4', '5', '2026-08-29 22:00:00+07', '2026-08-30 06:00:00+07', '320', '298'),
('149', '29', '5', '30', '2026-08-27 06:00:00+07', '2026-08-27 12:00:00+07', '360', '355'),
('150', '30', '30', '23', '2026-08-31 22:00:00+07', '2026-09-01 03:00:00+07', '600', '531'),
('151', '31', '1', '2', '2026-09-01 22:00:00+07', '2026-09-02 03:00:00+07', '180', '170'),
('152', '32', '26', '8', '2026-09-04 22:00:00+07', '2026-09-05 03:00:00+07', '257', '224'),
('153', '33', '27', '21', '2026-08-28 06:00:00+07', '2026-08-28 14:00:00+07', '720', '563'),
('154', '34', '16', '18', '2026-09-06 06:00:00+07', '2026-09-06 12:00:00+07', '196', '179'),
('155', '35', '5', '4', '2026-09-10 14:00:00+07', '2026-09-10 21:00:00+07', '315', '278'),
('156', '36', '12', '4', '2026-09-12 14:00:00+07', '2026-09-12 20:00:00+07', '432', '402'),
('157', '37', '19', '12', '2026-09-17 06:00:00+07', '2026-09-17 14:00:00+07', '1440', '1165'),
('158', '38', '14', '8', '2026-09-14 22:00:00+07', '2026-09-15 04:00:00+07', '240', '211'),
('159', '39', '9', '21', '2026-09-21 06:00:00+07', '2026-09-21 10:00:00+07', '240', '215'),
('160', '40', '22', '28', '2026-09-19 14:00:00+07', '2026-09-19 22:00:00+07', '960', '832'),
('161', '41', '23', '24', '2026-09-17 06:00:00+07', '2026-09-17 11:00:00+07', '180', '168'),
('162', '42', '12', '5', '2026-09-16 22:00:00+07', '2026-09-17 04:00:00+07', '309', '298'),
('163', '43', '1', '29', '2026-09-28 22:00:00+07', '2026-09-29 04:00:00+07', '540', '483'),
('164', '44', '20', '20', '2026-10-01 22:00:00+07', '2026-10-02 02:00:00+07', '131', '127'),
('165', '45', '21', '20', '2026-09-27 22:00:00+07', '2026-09-28 03:00:00+07', '225', '176'),
('166', '46', '16', '3', '2026-10-03 06:00:00+07', '2026-10-03 11:00:00+07', '360', '324'),
('167', '47', '29', '17', '2026-09-29 22:00:00+07', '2026-09-30 05:00:00+07', '1260', '912'),
('168', '48', '12', '11', '2026-09-27 22:00:00+07', '2026-09-28 03:00:00+07', '200', '156'),
('169', '49', '19', '5', '2026-10-08 22:00:00+07', '2026-10-09 04:00:00+07', '360', '218'),
('170', '50', '26', '17', '2026-10-04 22:00:00+07', '2026-10-05 04:00:00+07', '720', '669'),
('171', '51', '3', '14', '2026-10-04 22:00:00+07', '2026-10-05 06:00:00+07', '288', '199'),
('172', '52', '16', '18', '2026-10-05 06:00:00+07', '2026-10-05 14:00:00+07', '411', '376'),
('173', '53', '29', '13', '2026-10-11 14:00:00+07', '2026-10-11 20:00:00+07', '540', '437'),
('174', '54', '24', '3', '2026-10-15 06:00:00+07', '2026-10-15 14:00:00+07', '262', '191'),
('175', '55', '25', '29', '2026-10-11 22:00:00+07', '2026-10-12 05:00:00+07', '315', '287'),
('176', '56', '20', '16', '2026-10-22 14:00:00+07', '2026-10-22 20:00:00+07', '432', '398'),
('177', '57', '9', '15', '2026-10-24 06:00:00+07', '2026-10-24 12:00:00+07', '1080', '878'),
('178', '58', '4', '13', '2026-10-21 14:00:00+07', '2026-10-21 19:00:00+07', '200', '174'),
('179', '59', '29', '17', '2026-10-29 22:00:00+07', '2026-10-30 05:00:00+07', '420', '318'),
('180', '60', '12', '14', '2026-10-24 22:00:00+07', '2026-10-25 04:00:00+07', '720', '615'),
('181', '1', '13', '24', '2026-07-05 06:00:00+07', '2026-07-05 12:00:00+07', '216', '192'),
('182', '2', '26', '3', '2026-07-06 06:00:00+07', '2026-07-06 13:00:00+07', '360', '339'),
('183', '3', '15', '2', '2026-07-10 22:00:00+07', '2026-07-11 05:00:00+07', '630', '538'),
('184', '4', '28', '9', '2026-07-11 06:00:00+07', '2026-07-11 12:00:00+07', '196', '148'),
('185', '5', '17', '2', '2026-07-04 22:00:00+07', '2026-07-05 02:00:00+07', '180', '159'),
('186', '6', '24', '4', '2026-07-15 14:00:00+07', '2026-07-15 19:00:00+07', '360', '303'),
('187', '7', '1', '29', '2026-07-17 22:00:00+07', '2026-07-18 04:00:00+07', '1080', '953'),
('188', '8', '2', '4', '2026-07-22 14:00:00+07', '2026-07-22 19:00:00+07', '200', '175'),
('189', '9', '27', '9', '2026-07-14 06:00:00+07', '2026-07-14 12:00:00+07', '360', '321'),
('190', '10', '22', '21', '2026-07-23 06:00:00+07', '2026-07-23 11:00:00+07', '600', '519'),
('191', '11', '11', '26', '2026-07-21 22:00:00+07', '2026-07-22 03:00:00+07', '180', '156'),
('192', '12', '24', '29', '2026-07-28 22:00:00+07', '2026-07-29 04:00:00+07', '309', '252'),
('193', '13', '1', '9', '2026-07-24 06:00:00+07', '2026-07-24 10:00:00+07', '360', '327'),
('194', '14', '8', '24', '2026-08-01 06:00:00+07', '2026-08-01 14:00:00+07', '262', '238'),
('195', '15', '15', '6', '2026-07-31 06:00:00+07', '2026-07-31 12:00:00+07', '270', '244'),
('196', '16', '10', '17', '2026-07-30 22:00:00+07', '2026-07-31 05:00:00+07', '504', '439'),
('197', '17', '17', '28', '2026-08-04 14:00:00+07', '2026-08-04 20:00:00+07', '1080', '965'),
('198', '18', '6', '2', '2026-07-31 22:00:00+07', '2026-08-01 04:00:00+07', '240', '217'),
('199', '19', '19', '25', '2026-08-09 14:00:00+07', '2026-08-09 21:00:00+07', '420', '323'),
('200', '20', '14', '10', '2026-08-14 14:00:00+07', '2026-08-14 18:00:00+07', '480', '413');
INSERT INTO production_runs (run_id, order_id, machine_id, operator_id, start_time, end_time, target_qty, produced_qty) OVERRIDING SYSTEM VALUE VALUES
('201', '21', '9', '19', '2026-08-14 14:00:00+07', '2026-08-14 19:00:00+07', '180', '122'),
('202', '22', '10', '9', '2026-08-15 06:00:00+07', '2026-08-15 13:00:00+07', '360', '347'),
('203', '23', '29', '23', '2026-08-11 22:00:00+07', '2026-08-12 03:00:00+07', '450', '376'),
('204', '24', '30', '12', '2026-08-18 06:00:00+07', '2026-08-18 10:00:00+07', '131', '115'),
('205', '25', '25', '16', '2026-08-18 14:00:00+07', '2026-08-18 22:00:00+07', '360', '307'),
('206', '26', '14', '28', '2026-08-18 14:00:00+07', '2026-08-18 20:00:00+07', '432', '401'),
('207', '27', '3', '12', '2026-08-29 06:00:00+07', '2026-08-29 13:00:00+07', '1260', '1124'),
('208', '28', '28', '25', '2026-08-23 14:00:00+07', '2026-08-23 21:00:00+07', '280', '266'),
('209', '29', '29', '30', '2026-09-01 06:00:00+07', '2026-09-01 12:00:00+07', '360', '295'),
('210', '30', '12', '19', '2026-08-23 14:00:00+07', '2026-08-23 19:00:00+07', '600', '596'),
('211', '31', '1', '12', '2026-09-04 06:00:00+07', '2026-09-04 14:00:00+07', '288', '246'),
('212', '32', '8', '22', '2026-09-03 14:00:00+07', '2026-09-03 20:00:00+07', '309', '254'),
('213', '33', '9', '5', '2026-08-31 22:00:00+07', '2026-09-01 06:00:00+07', '720', '617'),
('214', '34', '4', '11', '2026-09-05 22:00:00+07', '2026-09-06 04:00:00+07', '196', '163'),
('215', '35', '29', '14', '2026-09-05 22:00:00+07', '2026-09-06 06:00:00+07', '360', '322'),
('216', '36', '18', '24', '2026-09-05 06:00:00+07', '2026-09-05 10:00:00+07', '288', '219'),
('217', '37', '25', '29', '2026-09-17 22:00:00+07', '2026-09-18 03:00:00+07', '900', '824'),
('218', '38', '2', '13', '2026-09-17 14:00:00+07', '2026-09-17 18:00:00+07', '160', '147'),
('219', '39', '27', '25', '2026-09-12 14:00:00+07', '2026-09-12 21:00:00+07', '420', '370'),
('220', '40', '10', '26', '2026-09-18 22:00:00+07', '2026-09-19 05:00:00+07', '840', '804'),
('221', '41', '17', '9', '2026-09-16 06:00:00+07', '2026-09-16 13:00:00+07', '252', '227'),
('222', '42', '12', '26', '2026-09-24 22:00:00+07', '2026-09-25 04:00:00+07', '309', '249'),
('223', '43', '19', '26', '2026-09-18 22:00:00+07', '2026-09-19 05:00:00+07', '630', '489'),
('224', '44', '8', '23', '2026-09-24 22:00:00+07', '2026-09-25 05:00:00+07', '229', '190'),
('225', '45', '27', '30', '2026-09-29 06:00:00+07', '2026-09-29 12:00:00+07', '270', '251'),
('226', '46', '28', '3', '2026-09-26 06:00:00+07', '2026-09-26 14:00:00+07', '576', '512'),
('227', '47', '23', '23', '2026-09-29 22:00:00+07', '2026-09-30 04:00:00+07', '1080', '811'),
('228', '48', '30', '18', '2026-09-29 06:00:00+07', '2026-09-29 13:00:00+07', '280', '248'),
('229', '49', '7', '25', '2026-10-04 14:00:00+07', '2026-10-04 18:00:00+07', '240', '192'),
('230', '50', '2', '3', '2026-10-14 06:00:00+07', '2026-10-14 10:00:00+07', '480', '366'),
('231', '51', '21', '15', '2026-10-09 06:00:00+07', '2026-10-09 11:00:00+07', '180', '152'),
('232', '52', '22', '26', '2026-10-12 22:00:00+07', '2026-10-13 03:00:00+07', '257', '199'),
('233', '53', '29', '18', '2026-10-15 06:00:00+07', '2026-10-15 12:00:00+07', '540', '492'),
('234', '54', '30', '20', '2026-10-15 22:00:00+07', '2026-10-16 02:00:00+07', '131', '123'),
('235', '55', '7', '27', '2026-10-24 06:00:00+07', '2026-10-24 10:00:00+07', '180', '129'),
('236', '56', '20', '11', '2026-10-21 22:00:00+07', '2026-10-22 05:00:00+07', '504', '442'),
('237', '57', '3', '8', '2026-10-21 22:00:00+07', '2026-10-22 05:00:00+07', '1260', '1180'),
('238', '58', '16', '8', '2026-10-18 22:00:00+07', '2026-10-19 05:00:00+07', '280', '224'),
('239', '59', '23', '10', '2026-10-28 14:00:00+07', '2026-10-28 18:00:00+07', '240', '173'),
('240', '60', '30', '18', '2026-11-02 06:00:00+07', '2026-11-02 13:00:00+07', '840', '707'),
('241', '1', '1', '12', '2026-07-07 06:00:00+07', '2026-07-07 10:00:00+07', '144', '104'),
('242', '2', '26', '20', '2026-07-08 22:00:00+07', '2026-07-09 03:00:00+07', '257', '221'),
('243', '3', '15', '6', '2026-07-09 06:00:00+07', '2026-07-09 10:00:00+07', '360', '336'),
('244', '4', '16', '21', '2026-07-07 06:00:00+07', '2026-07-07 12:00:00+07', '196', '165'),
('245', '5', '5', '26', '2026-07-15 22:00:00+07', '2026-07-16 04:00:00+07', '270', '251'),
('246', '6', '24', '3', '2026-07-09 06:00:00+07', '2026-07-09 12:00:00+07', '432', '341'),
('247', '7', '13', '10', '2026-07-09 14:00:00+07', '2026-07-09 22:00:00+07', '1440', '1206'),
('248', '8', '2', '5', '2026-07-20 22:00:00+07', '2026-07-21 05:00:00+07', '280', '256'),
('249', '9', '21', '21', '2026-07-20 06:00:00+07', '2026-07-20 13:00:00+07', '420', '417'),
('250', '10', '28', '26', '2026-07-24 22:00:00+07', '2026-07-25 04:00:00+07', '720', '616'),
('251', '11', '5', '11', '2026-07-23 22:00:00+07', '2026-07-24 06:00:00+07', '288', '257'),
('252', '12', '12', '14', '2026-07-17 22:00:00+07', '2026-07-18 04:00:00+07', '309', '278'),
('253', '13', '19', '19', '2026-07-28 14:00:00+07', '2026-07-28 20:00:00+07', '540', '518'),
('254', '14', '2', '16', '2026-07-21 14:00:00+07', '2026-07-21 21:00:00+07', '229', '187'),
('255', '15', '27', '15', '2026-08-01 06:00:00+07', '2026-08-01 12:00:00+07', '270', '223'),
('256', '16', '4', '26', '2026-07-31 22:00:00+07', '2026-08-01 03:00:00+07', '360', '267'),
('257', '17', '17', '23', '2026-08-05 22:00:00+07', '2026-08-06 03:00:00+07', '900', '662'),
('258', '18', '12', '28', '2026-07-31 14:00:00+07', '2026-07-31 21:00:00+07', '280', '280'),
('259', '19', '25', '15', '2026-08-10 06:00:00+07', '2026-08-10 11:00:00+07', '300', '252'),
('260', '20', '14', '18', '2026-08-12 06:00:00+07', '2026-08-12 12:00:00+07', '720', '468'),
('261', '21', '21', '8', '2026-08-15 22:00:00+07', '2026-08-16 04:00:00+07', '216', '177'),
('262', '22', '28', '6', '2026-08-13 06:00:00+07', '2026-08-13 14:00:00+07', '411', '332'),
('263', '23', '17', '10', '2026-08-15 14:00:00+07', '2026-08-15 21:00:00+07', '630', '466'),
('264', '24', '12', '24', '2026-08-22 06:00:00+07', '2026-08-22 12:00:00+07', '196', '157'),
('265', '25', '19', '17', '2026-08-15 22:00:00+07', '2026-08-16 04:00:00+07', '270', '257'),
('266', '26', '26', '16', '2026-08-25 14:00:00+07', '2026-08-25 22:00:00+07', '576', '462'),
('267', '27', '27', '8', '2026-08-18 22:00:00+07', '2026-08-19 04:00:00+07', '1080', '940'),
('268', '28', '10', '20', '2026-08-24 22:00:00+07', '2026-08-25 02:00:00+07', '160', '137'),
('269', '29', '23', '22', '2026-08-30 14:00:00+07', '2026-08-30 19:00:00+07', '300', '276'),
('270', '30', '12', '3', '2026-09-03 06:00:00+07', '2026-09-03 10:00:00+07', '480', '411'),
('271', '31', '13', '7', '2026-09-01 14:00:00+07', '2026-09-01 22:00:00+07', '288', '231'),
('272', '32', '8', '13', '2026-09-07 14:00:00+07', '2026-09-07 20:00:00+07', '309', '271'),
('273', '33', '21', '21', '2026-08-30 06:00:00+07', '2026-08-30 13:00:00+07', '630', '563'),
('274', '34', '10', '6', '2026-09-07 06:00:00+07', '2026-09-07 14:00:00+07', '262', '232'),
('275', '35', '29', '14', '2026-09-13 22:00:00+07', '2026-09-14 05:00:00+07', '315', '291'),
('276', '36', '30', '6', '2026-09-10 06:00:00+07', '2026-09-10 14:00:00+07', '576', '508'),
('277', '37', '7', '22', '2026-09-08 14:00:00+07', '2026-09-08 18:00:00+07', '720', '718'),
('278', '38', '2', '27', '2026-09-15 06:00:00+07', '2026-09-15 14:00:00+07', '320', '250'),
('279', '39', '15', '3', '2026-09-11 06:00:00+07', '2026-09-11 12:00:00+07', '360', '315'),
('280', '40', '16', '11', '2026-09-23 22:00:00+07', '2026-09-24 05:00:00+07', '840', '828'),
('281', '41', '23', '29', '2026-09-18 22:00:00+07', '2026-09-19 04:00:00+07', '216', '189'),
('282', '42', '18', '8', '2026-09-23 22:00:00+07', '2026-09-24 05:00:00+07', '360', '320'),
('283', '43', '7', '20', '2026-09-19 22:00:00+07', '2026-09-20 02:00:00+07', '360', '299'),
('284', '44', '8', '25', '2026-09-24 14:00:00+07', '2026-09-24 18:00:00+07', '131', '128'),
('285', '45', '21', '8', '2026-09-22 22:00:00+07', '2026-09-23 05:00:00+07', '315', '279'),
('286', '46', '22', '2', '2026-10-05 22:00:00+07', '2026-10-06 06:00:00+07', '576', '521'),
('287', '47', '29', '21', '2026-10-02 06:00:00+07', '2026-10-02 11:00:00+07', '900', '697'),
('288', '48', '18', '14', '2026-10-09 22:00:00+07', '2026-10-10 05:00:00+07', '280', '274'),
('289', '49', '19', '9', '2026-10-09 06:00:00+07', '2026-10-09 13:00:00+07', '420', '341'),
('290', '50', '26', '13', '2026-10-06 14:00:00+07', '2026-10-06 21:00:00+07', '840', '810'),
('291', '51', '21', '12', '2026-10-06 06:00:00+07', '2026-10-06 12:00:00+07', '216', '206'),
('292', '52', '10', '11', '2026-10-17 22:00:00+07', '2026-10-18 05:00:00+07', '360', '310'),
('293', '53', '5', '28', '2026-10-10 14:00:00+07', '2026-10-10 19:00:00+07', '450', '442'),
('294', '54', '30', '27', '2026-10-18 06:00:00+07', '2026-10-18 10:00:00+07', '131', '115'),
('295', '55', '7', '3', '2026-10-16 06:00:00+07', '2026-10-16 13:00:00+07', '315', '299'),
('296', '56', '2', '19', '2026-10-26 14:00:00+07', '2026-10-26 18:00:00+07', '288', '223'),
('297', '57', '9', '27', '2026-10-27 06:00:00+07', '2026-10-27 14:00:00+07', '1440', '1344'),
('298', '58', '16', '10', '2026-10-26 14:00:00+07', '2026-10-26 20:00:00+07', '240', '227'),
('299', '59', '29', '22', '2026-10-30 14:00:00+07', '2026-10-30 19:00:00+07', '300', '179'),
('300', '60', '18', '15', '2026-10-25 06:00:00+07', '2026-10-25 11:00:00+07', '600', '470');
SELECT setval(pg_get_serial_sequence('production_runs','run_id'), (SELECT max(run_id) FROM production_runs));

-- ---------- downtime_reasons : 8 แถว ----------
INSERT INTO downtime_reasons (reason_id, reason_name, category) OVERRIDING SYSTEM VALUE VALUES
('1', 'Machine breakdown', 'Unplanned'),
('2', 'Material shortage', 'Unplanned'),
('3', 'Changeover', 'Planned'),
('4', 'Tool wear', 'Unplanned'),
('5', 'Quality adjustment', 'Unplanned'),
('6', 'Operator absence', 'Unplanned'),
('7', 'Scheduled break', 'Planned'),
('8', 'Power outage', 'Unplanned');
SELECT setval(pg_get_serial_sequence('downtime_reasons','reason_id'), (SELECT max(reason_id) FROM downtime_reasons));

-- ---------- downtime_logs : 346 แถว ----------
INSERT INTO downtime_logs (downtime_id, run_id, reason_id, started_at, duration_minutes) OVERRIDING SYSTEM VALUE VALUES
('1', '1', '2', '2026-06-27 17:35:00+07', '20'),
('2', '2', '6', '2026-07-07 01:30:00+07', '32'),
('3', '2', '3', '2026-07-06 22:09:00+07', '48'),
('4', '2', '1', '2026-07-07 05:10:00+07', '31'),
('5', '3', '4', '2026-07-03 17:49:00+07', '26'),
('6', '4', '1', '2026-07-11 21:26:00+07', '28'),
('7', '6', '2', '2026-07-14 18:14:00+07', '32'),
('8', '7', '1', '2026-07-19 19:07:00+07', '20'),
('9', '7', '5', '2026-07-19 17:07:00+07', '11'),
('10', '7', '2', '2026-07-19 19:35:00+07', '49'),
('11', '9', '3', '2026-07-23 07:27:00+07', '23'),
('12', '11', '1', '2026-07-19 09:46:00+07', '23'),
('13', '11', '1', '2026-07-19 10:22:00+07', '12'),
('14', '12', '1', '2026-07-27 08:04:00+07', '15'),
('15', '12', '6', '2026-07-27 10:50:00+07', '26'),
('16', '13', '4', '2026-07-21 16:29:00+07', '18'),
('17', '13', '1', '2026-07-21 14:19:00+07', '24'),
('18', '14', '3', '2026-07-26 01:01:00+07', '11'),
('19', '15', '1', '2026-08-02 11:37:00+07', '15'),
('20', '16', '4', '2026-08-03 10:41:00+07', '11'),
('21', '17', '2', '2026-08-01 15:37:00+07', '41'),
('22', '17', '2', '2026-08-01 15:34:00+07', '38'),
('23', '19', '1', '2026-08-07 12:53:00+07', '35'),
('24', '19', '1', '2026-08-07 07:58:00+07', '22'),
('25', '20', '1', '2026-08-11 15:42:00+07', '17'),
('26', '21', '2', '2026-08-07 17:40:00+07', '53'),
('27', '21', '2', '2026-08-07 18:07:00+07', '10'),
('28', '22', '1', '2026-08-18 10:16:00+07', '15'),
('29', '22', '1', '2026-08-18 09:56:00+07', '13'),
('30', '22', '1', '2026-08-18 08:12:00+07', '19'),
('31', '23', '1', '2026-08-08 15:00:00+07', '13'),
('32', '23', '2', '2026-08-08 17:06:00+07', '12'),
('33', '24', '1', '2026-08-14 01:38:00+07', '35'),
('34', '26', '1', '2026-08-16 23:14:00+07', '45'),
('35', '27', '7', '2026-08-25 00:10:00+07', '18'),
('36', '28', '5', '2026-08-31 04:27:00+07', '10'),
('37', '29', '2', '2026-08-23 14:24:00+07', '38'),
('38', '29', '6', '2026-08-23 16:00:00+07', '10'),
('39', '29', '4', '2026-08-23 16:36:00+07', '20'),
('40', '30', '2', '2026-08-27 07:10:00+07', '36'),
('41', '30', '1', '2026-08-27 07:37:00+07', '30'),
('42', '30', '6', '2026-08-27 13:11:00+07', '21'),
('43', '31', '1', '2026-08-31 00:37:00+07', '24'),
('44', '34', '1', '2026-09-03 08:25:00+07', '47'),
('45', '35', '2', '2026-09-10 23:58:00+07', '28'),
('46', '38', '1', '2026-09-13 17:26:00+07', '33'),
('47', '38', '1', '2026-09-13 18:13:00+07', '10'),
('48', '38', '1', '2026-09-13 16:28:00+07', '43'),
('49', '39', '5', '2026-09-18 15:48:00+07', '44'),
('50', '39', '5', '2026-09-18 20:30:00+07', '10'),
('51', '39', '2', '2026-09-18 16:22:00+07', '30'),
('52', '40', '3', '2026-09-11 09:32:00+07', '11'),
('53', '40', '5', '2026-09-11 07:40:00+07', '13'),
('54', '41', '1', '2026-09-19 14:14:00+07', '35'),
('55', '42', '6', '2026-09-16 03:46:00+07', '12'),
('56', '42', '2', '2026-09-16 00:26:00+07', '41'),
('57', '43', '2', '2026-09-28 07:43:00+07', '49'),
('58', '44', '1', '2026-09-29 12:33:00+07', '12'),
('59', '44', '1', '2026-09-29 08:46:00+07', '14'),
('60', '45', '6', '2026-10-03 09:33:00+07', '18'),
('61', '45', '6', '2026-10-03 07:47:00+07', '39'),
('62', '45', '4', '2026-10-03 07:23:00+07', '24'),
('63', '48', '4', '2026-10-07 12:14:00+07', '25'),
('64', '48', '1', '2026-10-07 06:03:00+07', '24'),
('65', '48', '4', '2026-10-07 11:36:00+07', '40'),
('66', '49', '1', '2026-09-30 16:33:00+07', '15'),
('67', '50', '8', '2026-10-03 06:58:00+07', '27'),
('68', '50', '1', '2026-10-03 07:04:00+07', '15'),
('69', '51', '4', '2026-10-14 19:16:00+07', '12'),
('70', '51', '1', '2026-10-14 18:36:00+07', '26'),
('71', '53', '2', '2026-10-09 22:18:00+07', '15'),
('72', '53', '1', '2026-10-10 01:44:00+07', '27'),
('73', '53', '1', '2026-10-09 23:51:00+07', '50'),
('74', '54', '8', '2026-10-14 07:54:00+07', '11'),
('75', '57', '6', '2026-10-22 23:07:00+07', '12'),
('76', '59', '7', '2026-10-21 10:41:00+07', '18'),
('77', '60', '1', '2026-10-29 15:24:00+07', '11'),
('78', '60', '2', '2026-10-29 18:47:00+07', '13'),
('79', '60', '5', '2026-10-29 16:55:00+07', '39'),
('80', '61', '1', '2026-07-07 17:05:00+07', '14'),
('81', '61', '3', '2026-07-07 18:47:00+07', '12'),
('82', '62', '2', '2026-07-02 08:39:00+07', '34'),
('83', '63', '7', '2026-07-09 23:43:00+07', '28'),
('84', '63', '6', '2026-07-10 02:32:00+07', '11'),
('85', '64', '6', '2026-07-15 01:04:00+07', '16'),
('86', '65', '1', '2026-07-08 19:42:00+07', '15'),
('87', '67', '3', '2026-07-19 18:05:00+07', '32'),
('88', '68', '1', '2026-07-18 07:52:00+07', '12'),
('89', '68', '1', '2026-07-18 09:11:00+07', '16'),
('90', '70', '1', '2026-07-22 06:57:00+07', '42'),
('91', '71', '4', '2026-07-23 03:49:00+07', '11'),
('92', '74', '5', '2026-08-03 00:15:00+07', '43'),
('93', '74', '3', '2026-08-03 01:20:00+07', '23'),
('94', '74', '1', '2026-08-03 01:16:00+07', '28'),
('95', '75', '7', '2026-07-26 08:41:00+07', '13'),
('96', '75', '5', '2026-07-26 07:48:00+07', '11'),
('97', '75', '8', '2026-07-26 09:14:00+07', '38'),
('98', '76', '1', '2026-07-27 06:21:00+07', '20'),
('99', '76', '7', '2026-07-27 09:09:00+07', '13'),
('100', '76', '2', '2026-07-27 06:54:00+07', '13');
INSERT INTO downtime_logs (downtime_id, run_id, reason_id, started_at, duration_minutes) OVERRIDING SYSTEM VALUE VALUES
('101', '78', '1', '2026-08-07 01:49:00+07', '19'),
('102', '79', '2', '2026-08-04 17:24:00+07', '37'),
('103', '79', '3', '2026-08-04 15:26:00+07', '11'),
('104', '79', '2', '2026-08-04 14:54:00+07', '13'),
('105', '80', '5', '2026-08-03 23:35:00+07', '23'),
('106', '82', '1', '2026-08-17 21:14:00+07', '28'),
('107', '82', '4', '2026-08-17 17:23:00+07', '18'),
('108', '84', '2', '2026-08-17 19:41:00+07', '10'),
('109', '85', '5', '2026-08-16 16:02:00+07', '20'),
('110', '86', '7', '2026-08-17 01:09:00+07', '49'),
('111', '86', '7', '2026-08-16 22:47:00+07', '28'),
('112', '86', '1', '2026-08-16 23:19:00+07', '32'),
('113', '87', '1', '2026-08-22 09:57:00+07', '27'),
('114', '87', '3', '2026-08-22 10:45:00+07', '11'),
('115', '87', '1', '2026-08-22 09:31:00+07', '21'),
('116', '88', '1', '2026-08-23 06:10:00+07', '14'),
('117', '88', '1', '2026-08-23 09:21:00+07', '14'),
('118', '90', '2', '2026-09-01 07:20:00+07', '11'),
('119', '93', '6', '2026-09-01 22:20:00+07', '19'),
('120', '94', '1', '2026-09-10 23:01:00+07', '37'),
('121', '94', '5', '2026-09-11 00:14:00+07', '39'),
('122', '94', '4', '2026-09-11 03:12:00+07', '22'),
('123', '96', '1', '2026-09-06 17:26:00+07', '10'),
('124', '97', '1', '2026-09-09 00:54:00+07', '17'),
('125', '98', '1', '2026-09-10 07:48:00+07', '29'),
('126', '98', '3', '2026-09-10 10:38:00+07', '18'),
('127', '99', '4', '2026-09-10 07:23:00+07', '23'),
('128', '99', '1', '2026-09-10 10:53:00+07', '41'),
('129', '99', '4', '2026-09-10 06:38:00+07', '13'),
('130', '100', '8', '2026-09-19 04:16:00+07', '16'),
('131', '101', '5', '2026-09-16 14:11:00+07', '16'),
('132', '101', '2', '2026-09-16 16:04:00+07', '12'),
('133', '102', '2', '2026-09-21 02:23:00+07', '21'),
('134', '103', '1', '2026-09-25 01:40:00+07', '18'),
('135', '104', '3', '2026-09-28 16:27:00+07', '34'),
('136', '105', '8', '2026-10-01 14:32:00+07', '28'),
('137', '105', '1', '2026-10-01 14:40:00+07', '11'),
('138', '105', '1', '2026-10-01 17:13:00+07', '13'),
('139', '107', '1', '2026-09-28 08:59:00+07', '12'),
('140', '107', '1', '2026-09-28 08:16:00+07', '15'),
('141', '108', '5', '2026-10-01 14:30:00+07', '10'),
('142', '110', '5', '2026-10-02 16:05:00+07', '13'),
('143', '110', '6', '2026-10-02 17:26:00+07', '24'),
('144', '112', '3', '2026-10-15 09:41:00+07', '14'),
('145', '113', '1', '2026-10-08 08:51:00+07', '58'),
('146', '115', '7', '2026-10-17 15:38:00+07', '16'),
('147', '116', '4', '2026-10-25 08:54:00+07', '25'),
('148', '117', '2', '2026-10-22 14:15:00+07', '29'),
('149', '117', '2', '2026-10-22 16:07:00+07', '17'),
('150', '117', '4', '2026-10-22 15:43:00+07', '34'),
('151', '119', '2', '2026-10-28 11:18:00+07', '31'),
('152', '119', '3', '2026-10-28 07:58:00+07', '13'),
('153', '119', '1', '2026-10-28 10:52:00+07', '42'),
('154', '120', '1', '2026-10-31 01:55:00+07', '14'),
('155', '120', '1', '2026-10-30 22:33:00+07', '11'),
('156', '120', '1', '2026-10-30 23:19:00+07', '22'),
('157', '121', '2', '2026-07-03 08:20:00+07', '11'),
('158', '121', '1', '2026-07-03 07:25:00+07', '36'),
('159', '121', '1', '2026-07-03 12:35:00+07', '22'),
('160', '122', '1', '2026-07-09 14:19:00+07', '19'),
('161', '124', '8', '2026-07-07 23:16:00+07', '23'),
('162', '125', '1', '2026-07-08 15:12:00+07', '42'),
('163', '126', '2', '2026-07-14 07:59:00+07', '15'),
('164', '127', '1', '2026-07-13 19:38:00+07', '14'),
('165', '128', '2', '2026-07-11 01:08:00+07', '14'),
('166', '128', '3', '2026-07-10 22:43:00+07', '14'),
('167', '129', '5', '2026-07-15 08:50:00+07', '50'),
('168', '129', '2', '2026-07-15 10:20:00+07', '19'),
('169', '129', '1', '2026-07-15 11:40:00+07', '10'),
('170', '130', '2', '2026-07-26 02:54:00+07', '41'),
('171', '132', '6', '2026-07-24 09:13:00+07', '13'),
('172', '134', '5', '2026-07-31 09:52:00+07', '32'),
('173', '134', '1', '2026-07-31 09:36:00+07', '30'),
('174', '135', '1', '2026-07-24 22:55:00+07', '40'),
('175', '138', '1', '2026-08-07 08:41:00+07', '25'),
('176', '138', '8', '2026-08-07 09:30:00+07', '18'),
('177', '138', '7', '2026-08-07 10:15:00+07', '11'),
('178', '139', '4', '2026-08-03 00:50:00+07', '12'),
('179', '139', '1', '2026-08-02 22:15:00+07', '30'),
('180', '142', '2', '2026-08-09 06:11:00+07', '28'),
('181', '144', '1', '2026-08-13 16:02:00+07', '18'),
('182', '144', '2', '2026-08-13 16:28:00+07', '14'),
('183', '145', '1', '2026-08-20 10:04:00+07', '14'),
('184', '148', '5', '2026-08-30 00:05:00+07', '11'),
('185', '150', '3', '2026-08-31 22:56:00+07', '11'),
('186', '153', '4', '2026-08-28 07:35:00+07', '21'),
('187', '153', '1', '2026-08-28 07:02:00+07', '22'),
('188', '154', '5', '2026-09-06 10:41:00+07', '18'),
('189', '157', '1', '2026-09-17 12:06:00+07', '39'),
('190', '157', '1', '2026-09-17 06:32:00+07', '19'),
('191', '157', '1', '2026-09-17 11:02:00+07', '11'),
('192', '158', '7', '2026-09-15 02:16:00+07', '11'),
('193', '160', '7', '2026-09-19 17:57:00+07', '24'),
('194', '165', '3', '2026-09-28 02:13:00+07', '16'),
('195', '165', '1', '2026-09-27 22:56:00+07', '11'),
('196', '167', '4', '2026-09-30 00:15:00+07', '31'),
('197', '167', '2', '2026-09-30 01:09:00+07', '23'),
('198', '167', '1', '2026-09-30 03:29:00+07', '17'),
('199', '168', '6', '2026-09-27 23:25:00+07', '27'),
('200', '168', '1', '2026-09-28 00:16:00+07', '25');
INSERT INTO downtime_logs (downtime_id, run_id, reason_id, started_at, duration_minutes) OVERRIDING SYSTEM VALUE VALUES
('201', '169', '1', '2026-10-09 02:58:00+07', '28'),
('202', '169', '2', '2026-10-08 23:49:00+07', '54'),
('203', '169', '1', '2026-10-08 22:16:00+07', '38'),
('204', '170', '1', '2026-10-05 01:55:00+07', '16'),
('205', '171', '4', '2026-10-05 04:05:00+07', '10'),
('206', '171', '1', '2026-10-05 02:57:00+07', '30'),
('207', '171', '8', '2026-10-05 02:30:00+07', '50'),
('208', '172', '5', '2026-10-05 09:55:00+07', '41'),
('209', '173', '4', '2026-10-11 17:09:00+07', '12'),
('210', '173', '2', '2026-10-11 16:33:00+07', '23'),
('211', '173', '1', '2026-10-11 18:56:00+07', '12'),
('212', '174', '8', '2026-10-15 08:03:00+07', '40'),
('213', '174', '1', '2026-10-15 08:16:00+07', '40'),
('214', '174', '2', '2026-10-15 07:30:00+07', '32'),
('215', '175', '1', '2026-10-11 22:06:00+07', '37'),
('216', '177', '4', '2026-10-24 08:29:00+07', '11'),
('217', '177', '2', '2026-10-24 08:42:00+07', '42'),
('218', '177', '7', '2026-10-24 08:11:00+07', '10'),
('219', '178', '1', '2026-10-21 15:33:00+07', '14'),
('220', '179', '4', '2026-10-29 23:49:00+07', '47'),
('221', '179', '1', '2026-10-29 23:20:00+07', '27'),
('222', '179', '1', '2026-10-30 03:08:00+07', '15'),
('223', '180', '5', '2026-10-25 02:20:00+07', '20'),
('224', '181', '3', '2026-07-05 11:05:00+07', '33'),
('225', '183', '7', '2026-07-11 04:29:00+07', '11'),
('226', '184', '3', '2026-07-11 08:08:00+07', '47'),
('227', '184', '8', '2026-07-11 09:53:00+07', '39'),
('228', '186', '1', '2026-07-15 14:38:00+07', '15'),
('229', '186', '4', '2026-07-15 15:14:00+07', '29'),
('230', '188', '1', '2026-07-22 18:24:00+07', '10'),
('231', '190', '7', '2026-07-23 10:27:00+07', '30'),
('232', '192', '4', '2026-07-29 01:43:00+07', '47'),
('233', '193', '8', '2026-07-24 08:42:00+07', '11'),
('234', '194', '3', '2026-08-01 08:07:00+07', '13'),
('235', '198', '3', '2026-08-01 00:10:00+07', '13'),
('236', '198', '2', '2026-07-31 23:03:00+07', '10'),
('237', '199', '1', '2026-08-09 17:26:00+07', '22'),
('238', '199', '1', '2026-08-09 14:26:00+07', '35'),
('239', '200', '3', '2026-08-14 17:45:00+07', '12'),
('240', '200', '3', '2026-08-14 14:49:00+07', '15'),
('241', '201', '4', '2026-08-14 14:50:00+07', '12'),
('242', '201', '3', '2026-08-14 18:09:00+07', '14'),
('243', '201', '1', '2026-08-14 15:08:00+07', '42'),
('244', '202', '1', '2026-08-15 12:06:00+07', '11'),
('245', '203', '6', '2026-08-11 23:54:00+07', '22'),
('246', '203', '3', '2026-08-11 22:29:00+07', '23'),
('247', '205', '7', '2026-08-18 16:16:00+07', '10'),
('248', '207', '3', '2026-08-29 10:28:00+07', '10'),
('249', '207', '2', '2026-08-29 11:11:00+07', '17'),
('250', '209', '1', '2026-09-01 08:53:00+07', '33'),
('251', '212', '3', '2026-09-03 16:39:00+07', '16'),
('252', '214', '3', '2026-09-06 02:13:00+07', '20'),
('253', '216', '4', '2026-09-05 09:10:00+07', '21'),
('254', '216', '1', '2026-09-05 08:18:00+07', '19'),
('255', '217', '6', '2026-09-18 02:23:00+07', '17'),
('256', '218', '1', '2026-09-17 14:03:00+07', '10'),
('257', '219', '1', '2026-09-12 18:10:00+07', '11'),
('258', '219', '1', '2026-09-12 18:16:00+07', '36'),
('259', '222', '2', '2026-09-24 23:12:00+07', '20'),
('260', '222', '1', '2026-09-24 22:58:00+07', '20'),
('261', '223', '1', '2026-09-18 23:13:00+07', '37'),
('262', '223', '8', '2026-09-19 01:11:00+07', '46'),
('263', '224', '1', '2026-09-24 22:47:00+07', '15'),
('264', '225', '8', '2026-09-29 10:14:00+07', '22'),
('265', '227', '3', '2026-09-30 02:05:00+07', '14'),
('266', '227', '1', '2026-09-30 02:51:00+07', '49'),
('267', '228', '3', '2026-09-29 10:39:00+07', '11'),
('268', '229', '1', '2026-10-04 14:54:00+07', '27'),
('269', '230', '1', '2026-10-14 07:59:00+07', '10'),
('270', '230', '1', '2026-10-14 06:42:00+07', '23'),
('271', '231', '1', '2026-10-09 08:42:00+07', '26'),
('272', '232', '1', '2026-10-12 22:16:00+07', '27'),
('273', '232', '7', '2026-10-13 02:20:00+07', '28'),
('274', '234', '1', '2026-10-16 01:11:00+07', '10'),
('275', '235', '3', '2026-10-24 07:38:00+07', '32'),
('276', '235', '4', '2026-10-24 07:52:00+07', '11'),
('277', '235', '1', '2026-10-24 07:35:00+07', '10'),
('278', '236', '1', '2026-10-22 01:59:00+07', '16'),
('279', '236', '6', '2026-10-21 22:19:00+07', '10'),
('280', '237', '1', '2026-10-22 01:50:00+07', '18'),
('281', '238', '2', '2026-10-19 00:49:00+07', '13'),
('282', '238', '2', '2026-10-19 02:07:00+07', '13'),
('283', '238', '1', '2026-10-19 01:34:00+07', '26'),
('284', '239', '3', '2026-10-28 17:18:00+07', '17'),
('285', '239', '4', '2026-10-28 16:15:00+07', '20'),
('286', '239', '3', '2026-10-28 14:38:00+07', '11'),
('287', '240', '7', '2026-11-02 10:19:00+07', '14'),
('288', '241', '3', '2026-07-07 06:14:00+07', '14'),
('289', '241', '8', '2026-07-07 08:01:00+07', '35'),
('290', '244', '6', '2026-07-07 09:51:00+07', '12'),
('291', '246', '6', '2026-07-09 09:49:00+07', '28'),
('292', '247', '1', '2026-07-09 18:37:00+07', '17'),
('293', '248', '2', '2026-07-21 03:02:00+07', '16'),
('294', '254', '7', '2026-07-21 15:11:00+07', '46'),
('295', '254', '3', '2026-07-21 15:46:00+07', '19'),
('296', '255', '1', '2026-08-01 08:13:00+07', '14'),
('297', '255', '4', '2026-08-01 09:55:00+07', '37'),
('298', '256', '1', '2026-08-01 00:42:00+07', '45'),
('299', '257', '1', '2026-08-05 23:31:00+07', '28'),
('300', '257', '2', '2026-08-06 02:20:00+07', '18');
INSERT INTO downtime_logs (downtime_id, run_id, reason_id, started_at, duration_minutes) OVERRIDING SYSTEM VALUE VALUES
('301', '259', '4', '2026-08-10 06:38:00+07', '13'),
('302', '259', '2', '2026-08-10 07:08:00+07', '30'),
('303', '260', '5', '2026-08-12 07:36:00+07', '13'),
('304', '260', '2', '2026-08-12 08:57:00+07', '38'),
('305', '260', '4', '2026-08-12 10:30:00+07', '40'),
('306', '261', '5', '2026-08-16 01:53:00+07', '14'),
('307', '262', '4', '2026-08-13 09:39:00+07', '18'),
('308', '262', '1', '2026-08-13 13:42:00+07', '16'),
('309', '263', '5', '2026-08-15 16:08:00+07', '39'),
('310', '263', '1', '2026-08-15 20:05:00+07', '21'),
('311', '263', '8', '2026-08-15 14:46:00+07', '35'),
('312', '264', '1', '2026-08-22 06:10:00+07', '32'),
('313', '264', '5', '2026-08-22 06:14:00+07', '18'),
('314', '266', '1', '2026-08-25 18:14:00+07', '11'),
('315', '266', '2', '2026-08-25 17:45:00+07', '30'),
('316', '267', '1', '2026-08-19 01:16:00+07', '14'),
('317', '269', '1', '2026-08-30 14:18:00+07', '22'),
('318', '270', '3', '2026-09-03 06:02:00+07', '17'),
('319', '271', '1', '2026-09-01 20:00:00+07', '13'),
('320', '271', '7', '2026-09-01 18:16:00+07', '20'),
('321', '272', '1', '2026-09-07 19:05:00+07', '32'),
('322', '273', '2', '2026-08-30 12:22:00+07', '17'),
('323', '274', '4', '2026-09-07 10:34:00+07', '10'),
('324', '278', '5', '2026-09-15 13:06:00+07', '17'),
('325', '278', '6', '2026-09-15 12:07:00+07', '13'),
('326', '278', '2', '2026-09-15 09:03:00+07', '42'),
('327', '279', '1', '2026-09-11 08:27:00+07', '25'),
('328', '283', '5', '2026-09-19 22:01:00+07', '14'),
('329', '285', '3', '2026-09-23 00:14:00+07', '20'),
('330', '286', '1', '2026-10-06 05:10:00+07', '16'),
('331', '287', '1', '2026-10-02 06:38:00+07', '17'),
('332', '287', '2', '2026-10-02 07:22:00+07', '12'),
('333', '289', '1', '2026-10-09 07:41:00+07', '19'),
('334', '289', '4', '2026-10-09 10:04:00+07', '22'),
('335', '289', '8', '2026-10-09 08:57:00+07', '23'),
('336', '290', '2', '2026-10-06 15:00:00+07', '13'),
('337', '291', '4', '2026-10-06 11:38:00+07', '15'),
('338', '295', '3', '2026-10-16 08:11:00+07', '12'),
('339', '296', '7', '2026-10-26 16:40:00+07', '23'),
('340', '297', '7', '2026-10-27 08:40:00+07', '16'),
('341', '297', '1', '2026-10-27 06:57:00+07', '10'),
('342', '299', '1', '2026-10-30 14:47:00+07', '23'),
('343', '299', '6', '2026-10-30 14:35:00+07', '54'),
('344', '299', '1', '2026-10-30 17:45:00+07', '28'),
('345', '300', '2', '2026-10-25 09:59:00+07', '35'),
('346', '300', '2', '2026-10-25 10:34:00+07', '16');
SELECT setval(pg_get_serial_sequence('downtime_logs','downtime_id'), (SELECT max(downtime_id) FROM downtime_logs));

-- ---------- defect_types : 10 แถว ----------
INSERT INTO defect_types (defect_type_id, defect_name, severity) OVERRIDING SYSTEM VALUE VALUES
('1', 'Scratch', 'Minor'),
('2', 'Dimension out of tolerance', 'Major'),
('3', 'Crack', 'Critical'),
('4', 'Burr', 'Minor'),
('5', 'Warping', 'Major'),
('6', 'Surface porosity', 'Major'),
('7', 'Misalignment', 'Major'),
('8', 'Discoloration', 'Minor'),
('9', 'Short shot', 'Major'),
('10', 'Contamination', 'Critical');
SELECT setval(pg_get_serial_sequence('defect_types','defect_type_id'), (SELECT max(defect_type_id) FROM defect_types));

-- ---------- quality_inspections : 300 แถว ----------
INSERT INTO quality_inspections (inspection_id, run_id, inspector_id, defect_type_id, inspected_qty, defect_qty, inspected_at) OVERRIDING SYSTEM VALUE VALUES
('1', '1', '9', '5', '23', '1', '2026-06-27 18:30:00+07'),
('2', '2', '10', '9', '59', '14', '2026-07-07 06:30:00+07'),
('3', '3', '11', '9', '121', '6', '2026-07-03 22:30:00+07'),
('4', '4', '12', '7', '46', '6', '2026-07-11 22:30:00+07'),
('5', '5', '13', NULL, '34', '0', '2026-07-16 10:30:00+07'),
('6', '6', '14', NULL, '62', '0', '2026-07-14 19:30:00+07'),
('7', '7', '8', '5', '178', '4', '2026-07-19 21:30:00+07'),
('8', '8', '9', NULL, '34', '0', '2026-07-21 19:30:00+07'),
('9', '9', '10', NULL, '59', '0', '2026-07-23 12:30:00+07'),
('10', '10', '11', '8', '91', '1', '2026-07-22 18:30:00+07'),
('11', '11', '12', NULL, '30', '0', '2026-07-19 11:30:00+07'),
('12', '12', '13', NULL, '58', '0', '2026-07-27 13:30:00+07'),
('13', '13', '14', '1', '50', '1', '2026-07-21 18:30:00+07'),
('14', '14', '8', '3', '42', '1', '2026-07-26 05:30:00+07'),
('15', '15', '9', NULL, '59', '0', '2026-08-02 13:30:00+07'),
('16', '16', '10', '8', '63', '12', '2026-08-03 11:30:00+07'),
('17', '17', '11', '5', '154', '5', '2026-08-01 20:30:00+07'),
('18', '18', '12', NULL, '48', '0', '2026-08-10 13:30:00+07'),
('19', '19', '13', '5', '81', '2', '2026-08-07 14:30:00+07'),
('20', '20', '14', '2', '99', '2', '2026-08-11 19:30:00+07'),
('21', '21', '8', '2', '26', '1', '2026-08-07 19:30:00+07'),
('22', '22', '9', NULL, '38', '0', '2026-08-18 11:30:00+07'),
('23', '23', '10', '2', '94', '3', '2026-08-08 20:30:00+07'),
('24', '24', '11', '5', '32', '1', '2026-08-14 04:30:00+07'),
('25', '25', '12', '3', '51', '3', '2026-08-16 12:30:00+07'),
('26', '26', '13', '2', '55', '1', '2026-08-17 03:30:00+07'),
('27', '27', '14', '10', '159', '26', '2026-08-25 03:30:00+07'),
('28', '28', '8', '3', '50', '1', '2026-08-31 05:30:00+07'),
('29', '29', '9', '5', '62', '4', '2026-08-23 21:30:00+07'),
('30', '30', '10', '9', '144', '22', '2026-08-27 14:30:00+07'),
('31', '31', '11', NULL, '32', '0', '2026-08-31 03:30:00+07'),
('32', '32', '12', NULL, '46', '0', '2026-08-29 19:30:00+07'),
('33', '33', '13', '1', '127', '2', '2026-08-28 14:30:00+07'),
('34', '34', '14', '5', '39', '1', '2026-09-03 13:30:00+07'),
('35', '35', '8', '6', '40', '1', '2026-09-11 03:30:00+07'),
('36', '36', '9', NULL, '54', '0', '2026-09-07 10:30:00+07'),
('37', '37', '10', '10', '187', '4', '2026-09-07 04:30:00+07'),
('38', '38', '11', '8', '27', '2', '2026-09-13 19:30:00+07'),
('39', '39', '12', '10', '62', '11', '2026-09-18 21:30:00+07'),
('40', '40', '13', '3', '104', '5', '2026-09-11 11:30:00+07'),
('41', '41', '14', '6', '24', '1', '2026-09-19 18:30:00+07'),
('42', '42', '8', '4', '61', '5', '2026-09-16 05:30:00+07'),
('43', '43', '9', '7', '110', '2', '2026-09-28 13:30:00+07'),
('44', '44', '10', '8', '42', '1', '2026-09-29 14:30:00+07'),
('45', '45', '11', '5', '22', '3', '2026-10-03 10:30:00+07'),
('46', '46', '12', '8', '81', '2', '2026-09-28 20:30:00+07'),
('47', '47', '13', NULL, '143', '0', '2026-09-30 10:30:00+07'),
('48', '48', '14', NULL, '37', '0', '2026-10-07 13:30:00+07'),
('49', '49', '8', '5', '59', '3', '2026-09-30 20:30:00+07'),
('50', '50', '9', '5', '94', '8', '2026-10-03 11:30:00+07'),
('51', '51', '10', NULL, '33', '0', '2026-10-14 20:30:00+07'),
('52', '52', '11', '9', '37', '1', '2026-10-12 02:30:00+07'),
('53', '53', '12', '9', '107', '8', '2026-10-10 06:30:00+07'),
('54', '54', '13', NULL, '21', '0', '2026-10-14 10:30:00+07'),
('55', '55', '14', '9', '49', '3', '2026-10-21 20:30:00+07'),
('56', '56', '8', '3', '54', '8', '2026-10-20 02:30:00+07'),
('57', '57', '9', '4', '199', '16', '2026-10-23 04:30:00+07'),
('58', '58', '10', NULL, '46', '0', '2026-10-21 12:30:00+07'),
('59', '59', '11', '5', '67', '3', '2026-10-21 12:30:00+07'),
('60', '60', '12', '9', '84', '3', '2026-10-29 19:30:00+07'),
('61', '61', '13', '2', '40', '3', '2026-07-07 21:30:00+07'),
('62', '62', '14', NULL, '44', '0', '2026-07-02 11:30:00+07'),
('63', '63', '8', '9', '104', '1', '2026-07-10 05:30:00+07'),
('64', '64', '9', '2', '30', '1', '2026-07-15 03:30:00+07'),
('65', '65', '10', '2', '55', '2', '2026-07-08 21:30:00+07'),
('66', '66', '11', '3', '65', '12', '2026-07-13 03:30:00+07'),
('67', '67', '12', '2', '180', '4', '2026-07-19 20:30:00+07'),
('68', '68', '13', '5', '48', '4', '2026-07-18 13:30:00+07'),
('69', '69', '14', '7', '72', '1', '2026-07-12 13:30:00+07'),
('70', '70', '8', '5', '76', '9', '2026-07-22 10:30:00+07'),
('71', '71', '9', '3', '45', '1', '2026-07-23 05:30:00+07'),
('72', '72', '10', '2', '55', '3', '2026-07-19 20:30:00+07'),
('73', '73', '11', NULL, '76', '0', '2026-08-02 03:30:00+07'),
('74', '74', '12', '5', '20', '1', '2026-08-03 02:30:00+07'),
('75', '75', '13', '3', '39', '4', '2026-07-26 12:30:00+07'),
('76', '76', '14', '1', '92', '18', '2026-07-27 14:30:00+07'),
('77', '77', '8', '9', '225', '3', '2026-08-04 13:30:00+07'),
('78', '78', '9', '1', '39', '6', '2026-08-07 04:30:00+07'),
('79', '79', '10', NULL, '61', '0', '2026-08-04 21:30:00+07'),
('80', '80', '11', '8', '98', '7', '2026-08-04 03:30:00+07'),
('81', '81', '12', '3', '38', '1', '2026-08-09 04:30:00+07'),
('82', '82', '13', NULL, '63', '0', '2026-08-17 22:30:00+07'),
('83', '83', '14', '9', '84', '2', '2026-08-13 11:30:00+07'),
('84', '84', '8', '5', '44', '12', '2026-08-17 22:30:00+07'),
('85', '85', '9', '5', '38', '2', '2026-08-16 19:30:00+07'),
('86', '86', '10', NULL, '54', '0', '2026-08-17 04:30:00+07'),
('87', '87', '11', '5', '133', '19', '2026-08-22 11:30:00+07'),
('88', '88', '12', '8', '32', '5', '2026-08-23 11:30:00+07'),
('89', '89', '13', '8', '70', '2', '2026-08-30 12:30:00+07'),
('90', '90', '14', '2', '132', '4', '2026-09-01 12:30:00+07'),
('91', '91', '8', '4', '42', '5', '2026-09-02 12:30:00+07'),
('92', '92', '9', '5', '69', '1', '2026-09-06 13:30:00+07'),
('93', '93', '10', '1', '82', '1', '2026-09-02 03:30:00+07'),
('94', '94', '11', NULL, '26', '0', '2026-09-11 04:30:00+07'),
('95', '95', '12', '4', '47', '2', '2026-09-03 20:30:00+07'),
('96', '96', '13', '6', '95', '3', '2026-09-06 21:30:00+07'),
('97', '97', '14', '2', '234', '2', '2026-09-09 05:30:00+07'),
('98', '98', '8', '8', '37', '2', '2026-09-10 12:30:00+07'),
('99', '99', '9', '6', '48', '1', '2026-09-10 12:30:00+07'),
('100', '100', '10', '8', '173', '9', '2026-09-19 06:30:00+07');
INSERT INTO quality_inspections (inspection_id, run_id, inspector_id, defect_type_id, inspected_qty, defect_qty, inspected_at) OVERRIDING SYSTEM VALUE VALUES
('101', '101', '11', NULL, '34', '0', '2026-09-16 20:30:00+07'),
('102', '102', '12', NULL, '59', '0', '2026-09-21 05:30:00+07'),
('103', '103', '13', NULL, '80', '0', '2026-09-25 03:30:00+07'),
('104', '104', '14', NULL, '22', '0', '2026-09-28 18:30:00+07'),
('105', '105', '8', NULL, '41', '0', '2026-10-01 20:30:00+07'),
('106', '106', '9', '4', '85', '1', '2026-09-26 05:30:00+07'),
('107', '107', '10', NULL, '119', '0', '2026-09-28 10:30:00+07'),
('108', '108', '11', '5', '29', '1', '2026-10-01 18:30:00+07'),
('109', '109', '12', '4', '93', '4', '2026-10-09 14:30:00+07'),
('110', '110', '13', '4', '77', '9', '2026-10-02 18:30:00+07'),
('111', '111', '14', NULL, '56', '0', '2026-10-04 14:30:00+07'),
('112', '112', '8', '6', '52', '5', '2026-10-15 12:30:00+07'),
('113', '113', '9', '6', '66', '4', '2026-10-08 11:30:00+07'),
('114', '114', '10', '5', '23', '1', '2026-10-20 02:30:00+07'),
('115', '115', '11', '10', '39', '2', '2026-10-17 19:30:00+07'),
('116', '116', '12', '3', '77', '2', '2026-10-25 12:30:00+07'),
('117', '117', '13', '7', '127', '4', '2026-10-22 19:30:00+07'),
('118', '118', '14', NULL, '56', '0', '2026-10-24 22:30:00+07'),
('119', '119', '8', '4', '46', '2', '2026-10-28 12:30:00+07'),
('120', '120', '9', '4', '129', '8', '2026-10-31 05:30:00+07'),
('121', '121', '10', '3', '43', '1', '2026-07-03 14:30:00+07'),
('122', '122', '11', '8', '46', '3', '2026-07-09 19:30:00+07'),
('123', '123', '12', '2', '80', '9', '2026-07-05 03:30:00+07'),
('124', '124', '13', '8', '33', '1', '2026-07-08 04:30:00+07'),
('125', '125', '14', '3', '41', '1', '2026-07-08 20:30:00+07'),
('126', '126', '8', '4', '97', '1', '2026-07-14 13:30:00+07'),
('127', '127', '9', '3', '269', '5', '2026-07-13 22:30:00+07'),
('128', '128', '10', '8', '27', '1', '2026-07-11 02:30:00+07'),
('129', '129', '11', '4', '48', '2', '2026-07-15 12:30:00+07'),
('130', '130', '12', '5', '126', '7', '2026-07-26 04:30:00+07'),
('131', '131', '13', '3', '37', '1', '2026-07-24 12:30:00+07'),
('132', '132', '14', '9', '35', '2', '2026-07-24 10:30:00+07'),
('133', '133', '8', NULL, '76', '0', '2026-07-21 11:30:00+07'),
('134', '134', '9', '4', '37', '1', '2026-07-31 13:30:00+07'),
('135', '135', '10', '2', '35', '1', '2026-07-25 03:30:00+07'),
('136', '136', '11', '4', '76', '8', '2026-08-02 20:30:00+07'),
('137', '137', '12', '2', '187', '22', '2026-07-28 12:30:00+07'),
('138', '138', '13', '7', '47', '1', '2026-08-07 13:30:00+07'),
('139', '139', '14', '5', '60', '1', '2026-08-03 04:30:00+07'),
('140', '140', '8', '10', '120', '5', '2026-08-11 11:30:00+07'),
('141', '141', '9', '1', '34', '2', '2026-08-09 11:30:00+07'),
('142', '142', '10', '5', '34', '1', '2026-08-09 10:30:00+07'),
('143', '143', '11', '4', '82', '6', '2026-08-16 03:30:00+07'),
('144', '144', '12', '4', '28', '2', '2026-08-13 19:30:00+07'),
('145', '145', '13', '4', '66', '2', '2026-08-20 14:30:00+07'),
('146', '146', '14', '7', '112', '10', '2026-08-18 14:30:00+07'),
('147', '147', '8', '7', '227', '18', '2026-08-27 13:30:00+07'),
('148', '148', '9', '9', '59', '13', '2026-08-30 06:30:00+07'),
('149', '149', '10', '3', '71', '3', '2026-08-27 12:30:00+07'),
('150', '150', '11', '3', '106', '3', '2026-09-01 03:30:00+07'),
('151', '151', '12', '2', '34', '1', '2026-09-02 03:30:00+07'),
('152', '152', '13', '9', '44', '1', '2026-09-05 03:30:00+07'),
('153', '153', '14', '8', '112', '9', '2026-08-28 14:30:00+07'),
('154', '154', '8', '4', '35', '2', '2026-09-06 12:30:00+07'),
('155', '155', '9', '4', '55', '2', '2026-09-10 21:30:00+07'),
('156', '156', '10', '7', '80', '10', '2026-09-12 20:30:00+07'),
('157', '157', '11', NULL, '233', '0', '2026-09-17 14:30:00+07'),
('158', '158', '12', '2', '42', '1', '2026-09-15 04:30:00+07'),
('159', '159', '13', '4', '43', '1', '2026-09-21 10:30:00+07'),
('160', '160', '14', '7', '166', '37', '2026-09-19 22:30:00+07'),
('161', '161', '8', '3', '33', '1', '2026-09-17 11:30:00+07'),
('162', '162', '9', '9', '59', '1', '2026-09-17 04:30:00+07'),
('163', '163', '10', '9', '96', '2', '2026-09-29 04:30:00+07'),
('164', '164', '11', '4', '25', '1', '2026-10-02 02:30:00+07'),
('165', '165', '12', NULL, '35', '0', '2026-09-28 03:30:00+07'),
('166', '166', '13', '10', '64', '2', '2026-10-03 11:30:00+07'),
('167', '167', '14', '6', '182', '2', '2026-09-30 05:30:00+07'),
('168', '168', '8', '8', '31', '3', '2026-09-28 03:30:00+07'),
('169', '169', '9', NULL, '43', '0', '2026-10-09 04:30:00+07'),
('170', '170', '10', NULL, '133', '0', '2026-10-05 04:30:00+07'),
('171', '171', '11', '3', '39', '2', '2026-10-05 06:30:00+07'),
('172', '172', '12', NULL, '75', '0', '2026-10-05 14:30:00+07'),
('173', '173', '13', '6', '87', '9', '2026-10-11 20:30:00+07'),
('174', '174', '14', '2', '38', '3', '2026-10-15 14:30:00+07'),
('175', '175', '8', '2', '57', '1', '2026-10-12 05:30:00+07'),
('176', '176', '9', NULL, '79', '0', '2026-10-22 20:30:00+07'),
('177', '177', '10', '5', '175', '11', '2026-10-24 12:30:00+07'),
('178', '178', '11', '10', '34', '4', '2026-10-21 19:30:00+07'),
('179', '179', '12', '6', '63', '1', '2026-10-30 05:30:00+07'),
('180', '180', '13', '8', '123', '13', '2026-10-25 04:30:00+07'),
('181', '181', '14', '10', '38', '1', '2026-07-05 12:30:00+07'),
('182', '182', '8', '4', '67', '2', '2026-07-06 13:30:00+07'),
('183', '183', '9', '3', '107', '7', '2026-07-11 05:30:00+07'),
('184', '184', '10', '10', '29', '2', '2026-07-11 12:30:00+07'),
('185', '185', '11', NULL, '31', '0', '2026-07-05 02:30:00+07'),
('186', '186', '12', '3', '60', '12', '2026-07-15 19:30:00+07'),
('187', '187', '13', '1', '190', '8', '2026-07-18 04:30:00+07'),
('188', '188', '14', NULL, '35', '0', '2026-07-22 19:30:00+07'),
('189', '189', '8', '3', '64', '5', '2026-07-14 12:30:00+07'),
('190', '190', '9', '6', '103', '1', '2026-07-23 11:30:00+07'),
('191', '191', '10', '8', '31', '2', '2026-07-22 03:30:00+07'),
('192', '192', '11', '3', '50', '16', '2026-07-29 04:30:00+07'),
('193', '193', '12', '4', '65', '4', '2026-07-24 10:30:00+07'),
('194', '194', '13', '5', '47', '3', '2026-08-01 14:30:00+07'),
('195', '195', '14', '10', '48', '2', '2026-07-31 12:30:00+07'),
('196', '196', '8', NULL, '87', '0', '2026-07-31 05:30:00+07'),
('197', '197', '9', '7', '193', '31', '2026-08-04 20:30:00+07'),
('198', '198', '10', '1', '43', '2', '2026-08-01 04:30:00+07'),
('199', '199', '11', '3', '64', '12', '2026-08-09 21:30:00+07'),
('200', '200', '12', '3', '82', '6', '2026-08-14 18:30:00+07');
INSERT INTO quality_inspections (inspection_id, run_id, inspector_id, defect_type_id, inspected_qty, defect_qty, inspected_at) OVERRIDING SYSTEM VALUE VALUES
('201', '201', '13', NULL, '24', '0', '2026-08-14 19:30:00+07'),
('202', '202', '14', NULL, '69', '0', '2026-08-15 13:30:00+07'),
('203', '203', '8', '7', '75', '9', '2026-08-12 03:30:00+07'),
('204', '204', '9', '7', '23', '1', '2026-08-18 10:30:00+07'),
('205', '205', '10', NULL, '61', '0', '2026-08-18 22:30:00+07'),
('206', '206', '11', '2', '80', '13', '2026-08-18 20:30:00+07'),
('207', '207', '12', '2', '224', '15', '2026-08-29 13:30:00+07'),
('208', '208', '13', '3', '53', '4', '2026-08-23 21:30:00+07'),
('209', '209', '14', '4', '59', '4', '2026-09-01 12:30:00+07'),
('210', '210', '8', '1', '119', '9', '2026-08-23 19:30:00+07'),
('211', '211', '9', NULL, '49', '0', '2026-09-04 14:30:00+07'),
('212', '212', '10', '9', '50', '2', '2026-09-03 20:30:00+07'),
('213', '213', '11', '9', '123', '1', '2026-09-01 06:30:00+07'),
('214', '214', '12', '3', '32', '3', '2026-09-06 04:30:00+07'),
('215', '215', '13', '6', '64', '9', '2026-09-06 06:30:00+07'),
('216', '216', '14', NULL, '43', '0', '2026-09-05 10:30:00+07'),
('217', '217', '8', '5', '164', '3', '2026-09-18 03:30:00+07'),
('218', '218', '9', '2', '29', '3', '2026-09-17 18:30:00+07'),
('219', '219', '10', '2', '74', '2', '2026-09-12 21:30:00+07'),
('220', '220', '11', '8', '160', '1', '2026-09-19 05:30:00+07'),
('221', '221', '12', '4', '45', '2', '2026-09-16 13:30:00+07'),
('222', '222', '13', '4', '49', '1', '2026-09-25 04:30:00+07'),
('223', '223', '14', '6', '97', '1', '2026-09-19 05:30:00+07'),
('224', '224', '8', NULL, '38', '0', '2026-09-25 05:30:00+07'),
('225', '225', '9', '10', '50', '6', '2026-09-29 12:30:00+07'),
('226', '226', '10', '3', '102', '1', '2026-09-26 14:30:00+07'),
('227', '227', '11', '1', '162', '9', '2026-09-30 04:30:00+07'),
('228', '228', '12', NULL, '49', '0', '2026-09-29 13:30:00+07'),
('229', '229', '13', '6', '38', '2', '2026-10-04 18:30:00+07'),
('230', '230', '14', '4', '73', '3', '2026-10-14 10:30:00+07'),
('231', '231', '8', '6', '30', '1', '2026-10-09 11:30:00+07'),
('232', '232', '9', '8', '39', '3', '2026-10-13 03:30:00+07'),
('233', '233', '10', '5', '98', '5', '2026-10-15 12:30:00+07'),
('234', '234', '11', NULL, '24', '0', '2026-10-16 02:30:00+07'),
('235', '235', '12', '4', '25', '2', '2026-10-24 10:30:00+07'),
('236', '236', '13', '6', '88', '1', '2026-10-22 05:30:00+07'),
('237', '237', '14', '2', '236', '6', '2026-10-22 05:30:00+07'),
('238', '238', '8', '2', '44', '2', '2026-10-19 05:30:00+07'),
('239', '239', '9', '3', '34', '6', '2026-10-28 18:30:00+07'),
('240', '240', '10', '10', '141', '6', '2026-11-02 13:30:00+07'),
('241', '241', '11', '5', '20', '1', '2026-07-07 10:30:00+07'),
('242', '242', '12', '7', '44', '7', '2026-07-09 03:30:00+07'),
('243', '243', '13', '9', '67', '2', '2026-07-09 10:30:00+07'),
('244', '244', '14', '3', '33', '3', '2026-07-07 12:30:00+07'),
('245', '245', '8', '6', '50', '1', '2026-07-16 04:30:00+07'),
('246', '246', '9', '5', '68', '3', '2026-07-09 12:30:00+07'),
('247', '247', '10', '2', '241', '21', '2026-07-09 22:30:00+07'),
('248', '248', '11', '1', '51', '4', '2026-07-21 05:30:00+07'),
('249', '249', '12', '9', '83', '1', '2026-07-20 13:30:00+07'),
('250', '250', '13', '5', '123', '2', '2026-07-25 04:30:00+07'),
('251', '251', '14', '9', '51', '2', '2026-07-24 06:30:00+07'),
('252', '252', '8', '2', '55', '4', '2026-07-18 04:30:00+07'),
('253', '253', '9', '8', '103', '1', '2026-07-28 20:30:00+07'),
('254', '254', '10', NULL, '37', '0', '2026-07-21 21:30:00+07'),
('255', '255', '11', '3', '44', '1', '2026-08-01 12:30:00+07'),
('256', '256', '12', '4', '53', '1', '2026-08-01 03:30:00+07'),
('257', '257', '13', '6', '132', '8', '2026-08-06 03:30:00+07'),
('258', '258', '14', '6', '56', '1', '2026-07-31 21:30:00+07'),
('259', '259', '8', '2', '50', '2', '2026-08-10 11:30:00+07'),
('260', '260', '9', NULL, '93', '0', '2026-08-12 12:30:00+07'),
('261', '261', '10', NULL, '35', '0', '2026-08-16 04:30:00+07'),
('262', '262', '11', '5', '66', '4', '2026-08-13 14:30:00+07'),
('263', '263', '12', '10', '93', '14', '2026-08-15 21:30:00+07'),
('264', '264', '13', NULL, '31', '0', '2026-08-22 12:30:00+07'),
('265', '265', '14', '1', '51', '4', '2026-08-16 04:30:00+07'),
('266', '266', '8', '7', '92', '1', '2026-08-25 22:30:00+07'),
('267', '267', '9', '9', '188', '2', '2026-08-19 04:30:00+07'),
('268', '268', '10', '2', '27', '1', '2026-08-25 02:30:00+07'),
('269', '269', '11', '7', '55', '1', '2026-08-30 19:30:00+07'),
('270', '270', '12', NULL, '82', '0', '2026-09-03 10:30:00+07'),
('271', '271', '13', '2', '46', '2', '2026-09-01 22:30:00+07'),
('272', '272', '14', NULL, '54', '0', '2026-09-07 20:30:00+07'),
('273', '273', '8', '7', '112', '3', '2026-08-30 13:30:00+07'),
('274', '274', '9', '8', '46', '1', '2026-09-07 14:30:00+07'),
('275', '275', '10', '7', '58', '7', '2026-09-14 05:30:00+07'),
('276', '276', '11', NULL, '101', '0', '2026-09-10 14:30:00+07'),
('277', '277', '12', '3', '143', '2', '2026-09-08 18:30:00+07'),
('278', '278', '13', '4', '50', '1', '2026-09-15 14:30:00+07'),
('279', '279', '14', NULL, '63', '0', '2026-09-11 12:30:00+07'),
('280', '280', '8', '7', '165', '19', '2026-09-24 05:30:00+07'),
('281', '281', '9', NULL, '37', '0', '2026-09-19 04:30:00+07'),
('282', '282', '10', '6', '64', '5', '2026-09-24 05:30:00+07'),
('283', '283', '11', '2', '59', '5', '2026-09-20 02:30:00+07'),
('284', '284', '12', '3', '25', '2', '2026-09-24 18:30:00+07'),
('285', '285', '13', NULL, '55', '0', '2026-09-23 05:30:00+07'),
('286', '286', '14', '9', '104', '13', '2026-10-06 06:30:00+07'),
('287', '287', '8', NULL, '139', '0', '2026-10-02 11:30:00+07'),
('288', '288', '9', '6', '54', '2', '2026-10-10 05:30:00+07'),
('289', '289', '10', '7', '68', '13', '2026-10-09 13:30:00+07'),
('290', '290', '11', '5', '162', '15', '2026-10-06 21:30:00+07'),
('291', '291', '12', '6', '41', '1', '2026-10-06 12:30:00+07'),
('292', '292', '13', '4', '62', '2', '2026-10-18 05:30:00+07'),
('293', '293', '14', '7', '88', '5', '2026-10-10 19:30:00+07'),
('294', '294', '8', NULL, '23', '0', '2026-10-18 10:30:00+07'),
('295', '295', '9', '1', '59', '2', '2026-10-16 13:30:00+07'),
('296', '296', '10', '3', '44', '1', '2026-10-26 18:30:00+07'),
('297', '297', '11', '2', '268', '11', '2026-10-27 14:30:00+07'),
('298', '298', '12', NULL, '45', '0', '2026-10-26 20:30:00+07'),
('299', '299', '13', '5', '35', '2', '2026-10-30 19:30:00+07'),
('300', '300', '14', '2', '94', '6', '2026-10-25 11:30:00+07');
SELECT setval(pg_get_serial_sequence('quality_inspections','inspection_id'), (SELECT max(inspection_id) FROM quality_inspections));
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
-- =====================================================================
-- ไฟล์ที่ 4 : ฟังก์ชันสำหรับระบบ Chat (Text-to-SQL แบบอ่านอย่างเดียว)
-- รันหลัง 01-03 ใน Supabase SQL Editor
-- ความปลอดภัย: SECURITY INVOKER (ใช้สิทธิ์และ RLS ของผู้ล็อกอิน) + บังคับ transaction
--              เป็น read-only + จำกัดเวลา 5 วินาที + จำกัดผลลัพธ์ 200 แถว + ตรวจรูปแบบคำสั่ง
-- =====================================================================
CREATE OR REPLACE FUNCTION public.chat_run_select(query text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  q text := btrim(query, E' \n\t\r;');
  result jsonb;
BEGIN
  IF q !~* '^(select|with)\s' THEN
    RAISE EXCEPTION 'อนุญาตเฉพาะคำสั่ง SELECT';
  END IF;
  IF q ~ ';' OR q ~ '--' OR q ~ '/\*' THEN
    RAISE EXCEPTION 'ห้ามมีหลายคำสั่งหรือคอมเมนต์ใน SQL';
  END IF;
  IF q ~* '\y(insert|update|delete|drop|alter|create|truncate|grant|revoke|copy|call|do|execute|vacuum|lock|set|reset|pg_[a-z_]+)\y' THEN
    RAISE EXCEPTION 'พบคำสั่งหรือฟังก์ชันที่ไม่อนุญาต';
  END IF;

  PERFORM set_config('transaction_read_only', 'on', true);
  PERFORM set_config('statement_timeout', '5000', true);

  EXECUTE format(
    'SELECT COALESCE(jsonb_agg(t), ''[]''::jsonb) FROM (SELECT * FROM (%s) AS q LIMIT 200) t', q)
  INTO result;
  RETURN result;
END $$;

REVOKE ALL ON FUNCTION public.chat_run_select(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.chat_run_select(text) TO authenticated;
