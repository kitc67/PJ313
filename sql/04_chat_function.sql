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
