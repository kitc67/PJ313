// Edge Function: chat  (วิธี B: Text-to-SQL แบบอ่านอย่างเดียว)
// Web -> Edge Function -> LLM -> ตรวจ SQL -> chat_run_select (read-only) -> Supabase
// ตั้งค่าที่ Secrets: LLM_API_KEY, LLM_BASE_URL, LLM_MODEL  (ห้ามใส่ใน repo)
import { createClient } from "npm:@supabase/supabase-js@2";
import { validateSql } from "./sqlGuard.ts";
import { SCHEMA_PROMPT } from "./schemaPrompt.ts";
import { createLlm, LlmError, type Msg } from "./llmClient.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

// โมเดลหลักจาก LLM_MODEL และโมเดลสำรองจาก LLM_FALLBACK_MODEL (คั่นหลายตัวด้วยเครื่องหมายจุลภาค)
const llm = createLlm({
  baseUrl: Deno.env.get("LLM_BASE_URL")!,
  apiKey: Deno.env.get("LLM_API_KEY")!,
  models: [
    Deno.env.get("LLM_MODEL")!,
    ...(Deno.env.get("LLM_FALLBACK_MODEL") ?? "").split(",").map((m) => m.trim()).filter(Boolean),
  ],
  // ไม่บังคับ: LLM_REASONING_EFFORT (เช่น low) ลดเวลาคิด, LLM_TIMEOUT_MS เวลารอต่อครั้ง (ค่าเริ่มต้น 30000)
  reasoningEffort: Deno.env.get("LLM_REASONING_EFFORT") || undefined,
  timeoutMs: Number(Deno.env.get("LLM_TIMEOUT_MS")) || undefined,
});

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const auth = req.headers.get("Authorization");
    if (!auth) return json({ error: "ต้องเข้าสู่ระบบก่อน" }, 401);
    const supa = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: auth } },
    });
    const { data: { user } } = await supa.auth.getUser();
    if (!user) return json({ error: "ต้องเข้าสู่ระบบก่อน" }, 401);

    const { question } = await req.json();
    if (!question || typeof question !== "string" || question.length > 500) {
      return json({ error: "คำถามว่างหรือยาวเกิน 500 ตัวอักษร" }, 400);
    }

    // 1) ให้ LLM สร้าง SQL (ลองซ้ำ 1 ครั้งถ้า SQL ใช้ไม่ได้)
    const msgs: Msg[] = [{ role: "system", content: SCHEMA_PROMPT }, { role: "user", content: question }];
    let sql = "", err = "";
    let rows: Record<string, unknown>[] | null = null;
    for (let i = 0; i < 2 && rows === null; i++) {
      const raw = await llm(msgs);
      const v = validateSql(raw);
      if (!v.ok) {
        err = v.error!; sql = raw.trim();
        msgs.push({ role: "assistant", content: raw }, { role: "user", content: `SQL ใช้ไม่ได้: ${err} แก้ใหม่ ตอบเฉพาะ SQL` });
        continue;
      }
      sql = v.sql!;
      const { data, error } = await supa.rpc("chat_run_select", { query: sql });
      if (error) {
        err = error.message;
        msgs.push({ role: "assistant", content: sql }, { role: "user", content: `รัน SQL แล้วเกิดข้อผิดพลาด: ${err} แก้ใหม่ ตอบเฉพาะ SQL` });
        continue;
      }
      rows = data as Record<string, unknown>[]; err = "";
    }

    // 2) ให้ LLM สรุปคำตอบจากข้อมูลจริงที่ดึงมาเท่านั้น
    let answer = "ขออภัย ระบบสร้างคำสั่งค้นข้อมูลที่ใช้งานได้ไม่สำเร็จ ลองถามใหม่ให้เจาะจงขึ้น";
    if (rows !== null && Deno.env.get("LLM_SKIP_SUMMARY") === "1") {
      // โหมดประหยัดโควตา: ไม่เรียก AI สรุป (ลดเหลือ 1 คำขอต่อคำถาม) ผู้ใช้ดู SQL และตารางผลลัพธ์แทน
      const th = /[\u0E00-\u0E7F]/.test(question);
      answer = rows.length === 0
        ? (th ? "ไม่พบข้อมูลที่ตรงกับคำถาม" : "No matching data found.")
        : (th ? `พบข้อมูล ${rows.length} แถว (ดู SQL และตารางผลลัพธ์ด้านล่าง)` : `Found ${rows.length} row(s). See the SQL and result table below.`);
    } else if (rows !== null) {
      try {
        answer = await llm([
          { role: "system", content: "คุณเป็นผู้ช่วยวิเคราะห์ข้อมูลโรงงาน สรุปคำตอบจากผลลัพธ์ที่ให้มาเท่านั้น ห้ามเดาหรือเพิ่มตัวเลขที่ไม่มีในผลลัพธ์ ตอบกระชับในภาษาเดียวกับคำถาม ถ้าผลลัพธ์ว่างให้บอกว่าไม่พบข้อมูล" },
          { role: "user", content: `คำถาม: ${question}\nผลลัพธ์ (JSON, แสดงไม่เกิน 30 แถวจากทั้งหมด ${rows.length} แถว):\n${JSON.stringify(rows.slice(0, 30))}` },
        ]);
      } catch (_e) {
        // ดึงข้อมูลสำเร็จแล้ว แต่ AI สรุปไม่ได้ชั่วคราว ให้ผู้ใช้ดูตารางผลลัพธ์แทน
        answer = "ดึงข้อมูลได้แล้ว แต่ระบบสรุปด้วย AI ไม่สำเร็จชั่วคราว กรุณาดูตารางผลลัพธ์ด้านล่าง หรือลองถามใหม่อีกครั้ง";
      }
    }

    // 3) บันทึกประวัติลง chat_logs (งานโบนัส)
    const { data: u } = await supa.from("users").select("user_id").eq("auth_id", user.id).maybeSingle();
    await supa.from("chat_logs").insert({
      user_id: u?.user_id ?? null, question, generated_sql: sql, answer,
      row_count: rows?.length ?? null, is_success: rows !== null,
    });

    return json({ answer, sql, rows: rows ?? [], columns: rows?.[0] ? Object.keys(rows[0]) : [], error: rows === null ? err : null });
  } catch (e) {
    const status = e instanceof LlmError ? e.status : 500;
    return json({ error: String((e as Error).message) }, status);
  }
});
