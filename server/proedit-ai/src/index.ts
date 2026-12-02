// ProEdit AI: a small Cloudflare Worker that plans auto edits for the ProEdit app.
// It holds the app owner's Gemini key, so users need no key. The phone sends its own analysis of
// the clips plus about 24 small frames; this Worker asks Gemini (or, later, Claude for Pro) for the
// JSON edit plan and sends it back. Each phone gets a few free auto edits per day.

import { SYSTEM_PROMPT } from "./prompt";

export interface Env {
  LIMITS: KVNamespace;
  GEMINI_API_KEY: string;
  APP_KEY: string;
  ANTHROPIC_API_KEY?: string;
  GEMINI_MODEL: string;
  CLAUDE_MODEL: string;
  FREE_DAILY_LIMIT: string;
  IP_DAILY_LIMIT: string;
  GLOBAL_DAILY_LIMIT: string;
  PRO_ENABLED: string;
}

interface Frame {
  label: string;
  jpeg: string; // base64
}

interface AutoEditBody {
  tier?: string;
  request?: string;
  summary?: string;
  frames?: Frame[];
  appVersion?: string;
}

const MAX_FRAMES = 30;
const MAX_FRAME_B64 = 400_000; // about 300 KB per picture
const MAX_BODY = 9_000_000;
const MAX_TEXT = 20_000;

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url);
    if (req.method === "GET" && url.pathname === "/") return json({ ok: true, service: "proedit-ai" });
    if (req.method !== "POST" || url.pathname !== "/v1/auto-edit") return error(404, "Not found.");

    // The app key only keeps casual callers out; the real protection is the limits below.
    if (!env.APP_KEY || req.headers.get("X-ProEdit-Key") !== env.APP_KEY) return error(401, "This app is not allowed.");
    const install = (req.headers.get("X-ProEdit-Install") ?? "").slice(0, 64);
    if (!/^[A-Za-z0-9-]{8,64}$/.test(install)) return error(400, "Missing install id.");

    const length = Number(req.headers.get("Content-Length") ?? "0");
    if (length > MAX_BODY) return error(413, "Too much data. Try with fewer clips.");

    let body: AutoEditBody;
    try {
      body = (await req.json()) as AutoEditBody;
    } catch {
      return error(400, "Bad request.");
    }
    const frames = (body.frames ?? []).slice(0, MAX_FRAMES).filter(
      (f) => typeof f?.jpeg === "string" && f.jpeg.length > 0 && f.jpeg.length <= MAX_FRAME_B64,
    );
    const summary = String(body.summary ?? "").slice(0, MAX_TEXT);
    const request = String(body.request ?? "").slice(0, 2_000);
    if (!summary) return error(400, "No clips were sent.");

    // Daily limits: per phone, per network address, and for everyone together.
    const day = new Date().toISOString().slice(0, 10);
    const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
    const keys = {
      install: `d:${day}:i:${install}`,
      ip: `d:${day}:a:${ip}`,
      global: `d:${day}:all`,
    };
    const [usedInstall, usedIp, usedAll] = await Promise.all([
      count(env, keys.install),
      count(env, keys.ip),
      count(env, keys.global),
    ]);
    const perDay = int(env.FREE_DAILY_LIMIT, 10);
    if (usedAll >= int(env.GLOBAL_DAILY_LIMIT, 3000)) {
      return error(429, "ProEdit AI is very busy today. Please try again tomorrow.");
    }
    if (usedInstall >= perDay || usedIp >= int(env.IP_DAILY_LIMIT, 40)) {
      return error(429, `You've used today's ${perDay} free auto edits. Try again tomorrow.`);
    }

    const userText = `${summary}\n\nWhat I want: ${request || "A short, professional highlight video."}\n\nReply with the JSON edit plan only.`;
    const pro = body.tier === "pro" && env.PRO_ENABLED === "true" && !!env.ANTHROPIC_API_KEY;

    let plan: unknown;
    let model: string;
    try {
      // One retry: AI answers are sometimes cut off or not valid JSON.
      for (let attempt = 0; ; attempt++) {
        try {
          if (pro) {
            model = env.CLAUDE_MODEL;
            plan = parsePlan(await callClaude(env, userText, frames));
          } else {
            model = env.GEMINI_MODEL;
            plan = parsePlan(await callGemini(env, userText, frames));
          }
          break;
        } catch (e) {
          if (attempt >= 1 || e instanceof UpstreamError && e.status < 500 && e.status !== 429) throw e;
        }
      }
    } catch (e) {
      console.error("auto-edit failed", e instanceof Error ? e.message : e);
      if (e instanceof UpstreamError && e.status === 429) return error(429, "ProEdit AI is busy. Please try again in a minute.");
      return error(502, "ProEdit AI could not make a plan this time. Please try again.");
    }

    // Count only successful edits, after answering.
    ctx.waitUntil(Promise.all([bump(env, keys.install), bump(env, keys.ip), bump(env, keys.global)]));
    return json({ plan, model: model!, remaining: Math.max(0, perDay - usedInstall - 1) });
  },
};

// MARK: AI calls

class UpstreamError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

async function callGemini(env: Env, text: string, frames: Frame[]): Promise<string> {
  const parts: unknown[] = [];
  for (const f of frames) {
    parts.push({ text: String(f.label ?? "").slice(0, 200) });
    parts.push({ inline_data: { mime_type: "image/jpeg", data: f.jpeg } });
  }
  parts.push({ text });
  const res = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${env.GEMINI_MODEL}:generateContent`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: SYSTEM_PROMPT }] },
        contents: [{ role: "user", parts }],
        generationConfig: { responseMimeType: "application/json" },
      }),
    },
  );
  const data = (await res.json().catch(() => ({}))) as any;
  if (!res.ok) throw new UpstreamError(res.status, data?.error?.message ?? `Gemini ${res.status}`);
  const out = (data?.candidates?.[0]?.content?.parts ?? [])
    .filter((p: any) => !p.thought && typeof p.text === "string")
    .map((p: any) => p.text)
    .join("");
  if (!out) throw new UpstreamError(502, "Gemini sent an empty answer");
  return out;
}

async function callClaude(env: Env, text: string, frames: Frame[]): Promise<string> {
  const content: unknown[] = [];
  for (const f of frames) {
    content.push({ type: "text", text: String(f.label ?? "").slice(0, 200) });
    content.push({ type: "image", source: { type: "base64", media_type: "image/jpeg", data: f.jpeg } });
  }
  content.push({ type: "text", text });
  const res = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-api-key": env.ANTHROPIC_API_KEY!,
      "anthropic-version": "2026-10-21",
      "anthropic-beta": "server-side-fallback-2026-07-01",
    },
    body: JSON.stringify({
      model: env.CLAUDE_MODEL,
      max_tokens: 16000,
      system: SYSTEM_PROMPT,
      messages: [{ role: "user", content }],
      fallbacks: "default",
    }),
  });
  const data = (await res.json().catch(() => ({}))) as any;
  if (!res.ok) throw new UpstreamError(res.status, data?.error?.message ?? `Claude ${res.status}`);
  if (data?.stop_reason === "refusal") throw new UpstreamError(400, "Claude declined the request");
  const out = (data?.content ?? [])
    .filter((b: any) => b.type === "text")
    .map((b: any) => b.text)
    .join("");
  if (!out) throw new UpstreamError(502, "Claude sent an empty answer");
  return out;
}

/** Takes the JSON object out of the answer and checks it has segments. */
function parsePlan(text: string): unknown {
  const start = text.indexOf("{");
  const end = text.lastIndexOf("}");
  if (start < 0 || end <= start) throw new UpstreamError(502, "No JSON in the answer");
  const plan = JSON.parse(text.slice(start, end + 1));
  if (!Array.isArray(plan?.segments) || plan.segments.length === 0) throw new UpstreamError(502, "Plan has no segments");
  return plan;
}

// MARK: Limits

async function count(env: Env, key: string): Promise<number> {
  return int(await env.LIMITS.get(key), 0);
}

async function bump(env: Env, key: string): Promise<void> {
  // KV is not exact under heavy parallel use, which is fine for daily limits.
  const n = await count(env, key);
  await env.LIMITS.put(key, String(n + 1), { expirationTtl: 60 * 60 * 48 });
}

function int(v: string | null | undefined, fallback: number): number {
  const n = parseInt(v ?? "", 10);
  return Number.isFinite(n) ? n : fallback;
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "Content-Type": "application/json" } });
}

function error(status: number, message: string): Response {
  return json({ error: true, message }, status);
}
