ระบบวางแผนการผลิตและควบคุมคุณภาพ (AIE313 Project)

เว็บแอปจัดการข้อมูลการผลิตและคุณภาพ ใช้ Supabase (PostgreSQL + Auth + Edge Function) มี Login, CRUD, Dashboard จาก View และหน้า Chat ถามข้อมูลด้วย chat

 โครงสร้างโฟลเดอร์
| ที่อยู่ | หน้าที่ |
|---|---|
| `index.html` | เว็บแอปทั้งหมด (HTML + JavaScript) |
| `config.js` | ใส่ Supabase URL และ anon key |
| `sql/full_database.sql` | สร้างตาราง ข้อมูลจำลอง Views และฟังก์ชัน Chat ในไฟล์เดียว |
| `sql/01..04_*.sql` | ไฟล์เดียวกันแยกตามขั้นตอน |
| `sql/analysis_queries.sql` | Query วิเคราะห์ 18 คำสั่ง |
| `supabase/functions/chat/` | Edge Function ของ Chat (Text-to-SQL แบบอ่านอย่างเดียว) |

ขั้นตอนติดตั้ง
1. สร้างโปรเจกต์ Supabase ใหม่ (ใช้โปรเจกต์แยกเฉพาะงานนี้ เพราะสคริปต์ขึ้นต้นด้วย DROP TABLE) แล้วเปิด SQL Editor วาง `sql/full_database.sql` กด Run
2. Auth: Authentication > Providers > Email (ถ้าต้องการทดสอบเร็ว ปิด "Confirm email" ได้)
3. ตั้งค่า `config.js`** ด้วย Project URL และ anon public key จาก Project Settings > API (ห้ามใส่ service_role key)
4. Deploy Edge Function (Chat)**
   ```
   npx supabase login
   npx supabase link --project-ref <PROJECT_ID>
   npx supabase secrets set LLM_API_KEY=<คีย์ของคุณ> LLM_BASE_URL=<base url> LLM_MODEL=<ชื่อโมเดล>
   npx supabase functions deploy chat
   ```
   ตัวอย่าง `LLM_BASE_URL` (รูปแบบ OpenAI-compatible): Groq `https://api.groq.com/openai/v1`, Gemini `https://generativelanguage.googleapis.com/v1beta/openai`
   ชื่อโมเดลให้ดูจากหน้าเว็บของผู้ให้บริการที่ใช้อยู่ และบันทึกลงรายงานว่าใช้รุ่นใด
5. ทดสอบในเครื่อง: `python3 -m http.server 8000` แล้วเปิด http://localhost:8000
6. Deploy เว็บ: อัปโค้ดขึ้น GitHub แล้ว Import ที่ Vercel (Framework: Other, ไม่ต้องมี Build Command)

ความปลอดภัย (ข้อกำหนด: ห้ามมี API Key ใน repo)
- LLM API Key อยู่ใน Supabase Secrets เท่านั้น ไม่อยู่ในโค้ด
- `config.js` มีเฉพาะ anon key ซึ่งออกแบบให้เปิดเผยได้ ความปลอดภัยอยู่ที่ RLS (ทุกตารางให้เฉพาะผู้ล็อกอิน)
- Chat มีป้องกัน 2 ชั้น: (1) `sqlGuard.ts` ตรวจให้เป็น SELECT ตารางที่อนุญาตเท่านั้น (2) ฟังก์ชัน `chat_run_select` ในฐานข้อมูลบังคับ transaction เป็น read-only จำกัดเวลา 5 วินาที และ 200 แถว

คำถามทดสอบ Chat (อย่างน้อย 3 ประเภทตามโจทย์)
| ประเภท | ตัวอย่างคำถาม |
|----------|---------------------------------|
| ค้นหาทั่วไป | มีสินค้าอะไรบ้างที่ราคาขายเกิน 500 บาท |
| JOIN หลายตาราง | ลูกค้าคนไหนมีใบสั่งผลิตมากที่สุด |
| สรุป (Aggregation) | ผลผลิตรวมแยกตามไลน์ผลิต |
| ใช้ View | เครื่องจักรเครื่องไหนมีอัตราของเสียสูงสุด 3 อันดับ |
| ภาษาอังกฤษ | Which downtime reason caused the most minutes? |
