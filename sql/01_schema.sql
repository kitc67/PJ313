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
--=====================================================================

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

-- ---------- ส่วนที่ 5 : Row Level Security กับ สิทธิ์ ----------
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
