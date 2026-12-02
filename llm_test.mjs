// สคริปต์วัดความเร็ว LLM จากเครื่องคุณ (ไม่แก้อะไรในระบบ) ใช้หาว่าตั้งค่า reasoning_effort แบบไหนเร็วพอ
// วิธีรัน (จากโฟลเดอร์โปรเจกต์):
//   Mac/Linux:  LLM_API_KEY=คีย์ LLM_BASE_URL=https://generativelanguage.googleapis.com/v1beta/openai LLM_MODEL=ชื่อโมเดล node llm_test.mjs
//   PowerShell: $env:LLM_API_KEY="คีย์"; $env:LLM_BASE_URL="https://generativelanguage.googleapis.com/v1beta/openai"; $env:LLM_MODEL="ชื่อโมเดล"; node llm_test.mjs
import fs from "node:fs";

const { LLM_API_KEY: key, LLM_BASE_URL: base, LLM_MODEL: model } = process.env;
if (!key || !base || !model) {
  console.log("ต้องตั้งค่า LLM_API_KEY, LLM_BASE_URL และ LLM_MODEL ก่อน (ดูวิธีรันในคอมเมนต์ด้านบน)");
  process.exit(1);
}

// ใช้ system prompt จริงของระบบ เพื่อให้เวลาที่วัดได้ใกล้เคียงการใช้งานจริง
let system = "คุณเป็นผู้เชี่ยวชาญ SQL ตอบเป็น SQL เพียงคำสั่งเดียว";
try {
  const t = fs.readFileSync(process.argv[2] ?? "supabase/functions/chat/schemaPrompt.ts", "utf8");
  system = t.slice(t.indexOf("`") + 1, t.lastIndexOf("`"));
  console.log(`ใช้ schema prompt จริง (${system.length} ตัวอักษร)`);
} catch { console.log("ไม่พบ schemaPrompt.ts ใช้ prompt สั้นแทน (เวลาอาจต่ำกว่าการใช้งานจริง)"); }

const question = "เครื่องจักรเครื่องไหนมีอัตราของเสียสูงสุด 3 อันดับ";
console.log(`โมเดล: ${model}\n`);

for (const effort of [undefined, "minimal", "low"]) {
  const body = { model, temperature: 0, messages: [{ role: "system", content: system }, { role: "user", content: question }] };
  if (effort) body.reasoning_effort = effort;
  const label = `reasoning_effort=${effort ?? "(ไม่ระบุ)"}`;
  const t0 = Date.now();
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), 60000);
  try {
    const r = await fetch(`${base}/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: ctl.signal,
    });
    const txt = await r.text();
    const sec = ((Date.now() - t0) / 1000).toFixed(1);
    let out = txt;
    try { out = JSON.parse(txt).choices[0].message.content; } catch { /* แสดงข้อความดิบ */ }
    console.log(`${label} | HTTP ${r.status} | ${sec} วินาที\n   ${String(out).replace(/\s+/g, " ").slice(0, 170)}\n`);
  } catch (e) {
    console.log(`${label} | ${e.name === "AbortError" ? "ไม่ตอบภายใน 60 วินาที (timeout)" : "ผิดพลาด: " + e.message}\n`);
  } finally { clearTimeout(timer); }
}
