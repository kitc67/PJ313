// ตัวเรียก LLM (รูปแบบ OpenAI-compatible) พร้อมลองใหม่เมื่อผู้ให้บริการยุ่งหรือตอบช้า
// - 503/5xx: ลองโมเดลเดิมสูงสุด 3 ครั้ง (รอ 1s, 2s)
// - 429 (โควตาเต็ม): ไม่ลองโมเดลเดิมซ้ำ (รอ 1-2 วินาทีไม่ช่วย) ข้ามไปโมเดลสำรองทันที เพราะแต่ละรุ่นมีโควตาแยกกัน
// - timeout/เครือข่ายหลุด: ลองโมเดลเดิมได้อีก 1 ครั้ง แล้วสลับไปโมเดลสำรอง (ตอบช้าไม่ใช่ปัญหาที่หายเร็ว)
// - รวมเวลาต่อการเรียก 1 ครั้งไม่เกิน budgetMs เพื่อไม่ให้ฟังก์ชันค้างจนเกินเวลาของ Edge Function
export type Msg = { role: string; content: string };

export class LlmError extends Error {
  status: number;
  constructor(message: string, status = 500) {
    super(message);
    this.status = status;
  }
}

// สถานะที่ "ลองใหม่ได้" (ปัญหาชั่วคราว) ส่วน 400/401/403/404 เป็นข้อผิดพลาดของการตั้งค่า ไม่ลองซ้ำ
const RETRYABLE = new Set([408, 429, 500, 502, 503, 504]);

type Opts = {
  baseUrl: string;
  apiKey: string;
  models: string[]; // โมเดลหลัก ตามด้วยโมเดลสำรอง
  reasoningEffort?: string; // เช่น "low" ส่งไปเฉพาะเมื่อตั้งค่า (ลดเวลาคิดของโมเดลที่เป็น thinking model)
  fetchFn?: typeof fetch;
  sleepFn?: (ms: number) => Promise<void>;
  attempts?: number;
  timeoutMs?: number; // เวลารอต่อ 1 ครั้งที่ส่งคำขอ
  budgetMs?: number; // เวลารวมสูงสุดต่อการเรียก llm() 1 ครั้ง
};

export function createLlm(o: Opts) {
  const f = o.fetchFn ?? fetch;
  const sleep = o.sleepFn ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const attempts = o.attempts ?? 3;
  const timeoutMs = o.timeoutMs ?? 30000;
  const budgetMs = o.budgetMs ?? 60000;

  return async function llm(messages: Msg[]): Promise<string> {
    const deadline = Date.now() + budgetMs;
    let last = "";
    for (const model of o.models) {
      let timeouts = 0;
      for (let i = 0; i < attempts; i++) {
        const remaining = deadline - Date.now();
        if (remaining < 1000) {
          throw new LlmError(`ผู้ให้บริการ AI ตอบช้าเกินกำหนด (${last || "timeout"}) กรุณาลองใหม่อีกครั้งในอีกสักครู่`, 503);
        }
        const ctl = new AbortController();
        const timer = setTimeout(() => ctl.abort(), Math.min(timeoutMs, remaining));
        let slow = false;
        try {
          const body: Record<string, unknown> = { model, temperature: 0, messages };
          if (o.reasoningEffort) body.reasoning_effort = o.reasoningEffort;
          const r = await f(`${o.baseUrl}/chat/completions`, {
            method: "POST",
            headers: { Authorization: `Bearer ${o.apiKey}`, "Content-Type": "application/json" },
            body: JSON.stringify(body),
            signal: ctl.signal,
          });
          if (r.ok) {
            const d = await r.json();
            const text = d.choices?.[0]?.message?.content;
            if (typeof text === "string" && text.trim()) return text;
            last = `ตอบกลับว่าง (${model})`;
          } else {
            const detail = (await r.text()).replace(/\s+/g, " ").slice(0, 160);
            last = `${r.status} ${model}${detail ? ": " + detail : ""}`;
            if (!RETRYABLE.has(r.status)) {
              throw new LlmError(`LLM error ${r.status} (${model}): ${detail}`, 502);
            }
            if (r.status === 429) break; // โควตาเต็ม: ลองซ้ำไม่ช่วย ไปโมเดลถัดไป
          }
        } catch (e) {
          if (e instanceof LlmError) throw e;
          slow = (e as Error).name === "AbortError";
          last = `${slow ? "timeout" : "network"} ${model}`;
        } finally {
          clearTimeout(timer);
        }
        if (slow && ++timeouts >= 2) break; // ตอบช้าซ้ำ ไปโมเดลถัดไป
        if (i < attempts - 1) await sleep(1000 * 2 ** i);
      }
    }
    if (last.startsWith("429 ")) { // ความล้มเหลวสุดท้ายเป็นโควตาเต็ม
      throw new LlmError(`โควตาการเรียก AI เต็มชั่วคราว (${last}) ลองใหม่ในอีกประมาณ 1 นาที ถ้ายังไม่ได้ทั้งวันอาจเป็นโควตารายวัน`, 503);
    }
    throw new LlmError(`ผู้ให้บริการ AI ไม่ว่างหรือตอบช้า (${last}) กรุณาลองใหม่อีกครั้งในอีกสักครู่`, 503);
  };
}
