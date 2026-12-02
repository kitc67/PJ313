// ตัวตรวจ SQL ที่ LLM สร้าง ก่อนส่งไปรันในฐานข้อมูล (ชั้นป้องกันที่ 1)
// ชั้นที่ 2 อยู่ในฐานข้อมูล: ฟังก์ชัน chat_run_select (transaction แบบ read-only)
const ALLOWED = new Set<string>([
  "customers",
  "defect_types",
  "downtime_logs",
  "downtime_reasons",
  "machines",
  "operators",
  "production_lines",
  "production_orders",
  "production_runs",
  "products",
  "quality_inspections",
  "shifts",
  "users",
  "v_dashboard_kpi",
  "v_defect_by_type",
  "v_defect_rate_by_machine",
  "v_downtime_by_reason",
  "v_line_summary",
  "v_monthly_summary",
  "v_oee_by_machine",
  "v_operator_performance",
  "v_order_achievement",
]);

const FORBIDDEN =
  /\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|copy|call|do|execute|vacuum|lock|set|reset|pg_[a-z_]+)\b/i;

type Result = { ok: boolean; sql?: string; error?: string };
const fail = (error: string): Result => ({ ok: false, error });

export function validateSql(raw: string): Result {
  let sql = raw.trim().replace(/^```(?:sql)?/i, "").replace(/```$/, "").trim();
  sql = sql.replace(/;+\s*$/, "").trim();
  if (!/^(select|with)\s/i.test(sql)) return fail("ต้องเป็นคำสั่ง SELECT เท่านั้น");
  if (/;|--|\/\*/.test(sql)) return fail("ห้ามมีหลายคำสั่งหรือคอมเมนต์");
  if (FORBIDDEN.test(sql)) return fail("พบคำสั่งหรือฟังก์ชันที่ไม่อนุญาต");

  const noStr = sql.replace(/'(?:[^']|'')*'/g, "''");
  const cte = new Set<string>();
  for (const m of noStr.matchAll(/(?:\bwith|,)\s*([a-z_][a-z0-9_]*)\s+as\s*\(/gi)) {
    cte.add(m[1].toLowerCase());
  }
  const scan = noStr
    .replace(/\bextract\s*\(\s*\w+\s+from\b/gi, "extract(x,")
    .replace(/\bdistinct\s+from\b/gi, "dist");
  for (const m of scan.matchAll(/\b(?:from|join)\s+([a-z_][a-z0-9_.]*)/gi)) {
    const name = m[1].toLowerCase().replace(/^public\./, "");
    if (!ALLOWED.has(name) && !cte.has(name)) return fail(`ไม่อนุญาตให้ใช้ ${m[1]}`);
  }
  return { ok: true, sql };
}
