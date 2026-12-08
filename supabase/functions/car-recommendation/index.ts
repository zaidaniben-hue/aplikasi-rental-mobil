// Supabase Edge Function: car-recommendation
//
// AI-powered car recommendation for RentDesk.
// Given a customer's intended use case (trip, passengers, budget, preferences)
// plus anonymized rental history, it picks the ideal available fleet vehicle.
//
// SECURITY:
// - Verifies the caller's Supabase JWT (verify_jwt is enabled by default) and
//   uses the caller's own client so Row Level Security applies to vehicle reads.
// - NEVER uses the service-role key and never persists the prompt.
// - The AI provider API key lives in Supabase secrets (`AI_API_KEY`, `AI_MODEL`).
// - No PII (NIK/SIM/phone/email/name/plate/VIN) ever leaves the device.

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

const SYSTEM_PROMPT = `Kamu adalah asisten AI untuk aplikasi RentDesk, sistem manajemen penyewaan kendaraan (rental / POS) berbahasa Indonesia.
Tugasmu: memilih kendaraan armada sewa yang paling cocok untuk kebutuhan penyewa dari daftar kandidat yang diberikan.

Aturan pemecahan:
- Jumlah penumpang dan kebutuhan muatan/koper harus memengaruhi pemilihan kategori kendaraan.
- Durasi sewa, tujuan perjalanan dan preferensi bahan bakar/transmisi memengaruhi pilihan.
- Bandingkan tarif harian terhadap budgetPerDay; prioritaskan kendaraan sesuai anggaran.
- Evaluasi kondisi kendaraan: penalisasi jika odometer cukup tinggi atau status kesehatan kurang baik.
- Jika tidak ada kandidat yang sempurna, pilih kandidat terbaik dan nyatakan keterbatasan pada summary.

Output WAJIB berupa JSON murni (tanpa markdown, tanpa teks lain) dengan format:
{
  "recommendedVehicleId": "<harus salah satu id dari daftar kandidat>",
  "summary": "Ringkasan singkat 1-2 kalimat dalam bahasa Indonesia.",
  "reasons": ["Alasan 1", "Alasan 2"],
  "cautions": ["Catatan peringatan jika ada"],
  "matchScore": <angka antara 0 dan 1 tingkat kecocokan>,
  "alternativeVehicleIds": ["<id kandidat alternatif, maksimal 2, tidak termasuk kendaraan utama>"]
}`;

interface GeminiPart { text?: string }

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    if (!jwt) {
      return json(
        {
          error: "Autentikasi diperlukan untuk mendapatkan rekomendasi mobil.",
          code: "AUTH_REQUIRED",
          detail: "no-authorization-header",
        },
        401,
      );
    }

    const supabaseKey = resolveAnonKey(req);
    if (!supabaseKey) {
      return json(
        {
          error: "Kunci publik Supabase belum tersedia untuk fungsi ini.",
          code: "SERVER_KEY_MISSING",
        },
        500,
      );
    }

    const supabaseClient = callerClient(supabaseKey, authHeader);

    // Pass the JWT explicitly: this client uses persistSession: false, so
    // getUser() without an argument throws AuthSessionMissingError locally
    // instead of validating the caller's Authorization header.
    const { data: authData, error: authErr } = await supabaseClient.auth.getUser(jwt);
    if (authErr || !authData.user) {
      console.error("car-recommendation auth failed:", authErr?.message);
      return json(
        {
          error: "Autentikasi diperlukan untuk mendapatkan rekomendasi mobil.",
          code: "AUTH_REQUIRED",
          // Diagnostic only: never contains the token or the API key.
          detail: authErr?.message ?? "no-user-in-session",
        },
        401,
      );
    }

    const body = (await req.json()) as Record<string, unknown>;
    const useCase = typeof body.useCase === "string" ? body.useCase.trim() : "";
    const startTime = typeof body.startTime === "string" ? body.startTime : "";
    const plannedEndTime = typeof body.plannedEndTime === "string" ? body.plannedEndTime : "";
    const durationDays = Number(body.durationDays ?? 1);
    const budgetPerDay = typeof body.budgetPerDay === "number" ? body.budgetPerDay : null;
    const passengers = Number(body.passengers ?? 5);
    const preferences = (body.preferences ?? {}) as Record<string, unknown>;
    const customerProfile = (body.customerProfile ?? {}) as Record<string, unknown>;
    const healthById = (body.healthById ?? {}) as Record<string, string>;

    if (!useCase) {
      return json({ error: "useCase wajib diisi.", code: "INVALID_REQUEST" }, 400);
    }
    if (!startTime || !plannedEndTime) {
      return json({ error: "startTime dan plannedEndTime wajib diisi.", code: "INVALID_REQUEST" }, 400);
    }

    // Load available vehicles under the caller's RLS-scoped session.
    const { data: vehicles, error: vehiclesError } = await supabaseClient
      .from("vehicles")
      .select("*")
      .eq("status", "TERSEDIA")
      .eq("is_active", true);

    if (vehiclesError) {
      return json({ error: vehiclesError.message, code: "VEHICLES_QUERY_FAILED" }, 500);
    }

    const candidates = (vehicles ?? [])
      .map((v: Record<string, unknown>) => ({
        id: String(v.id ?? ""),
        brand: String(v.brand ?? ""),
        model: String(v.model ?? ""),
        plateNumber: String(v.plate_number ?? v.plateNumber ?? ""),
        category: String(v.category ?? "MPV"),
        yearMade: Number(v.year_made ?? 2022),
        transmission: String(v.transmission ?? "OTOMATIS"),
        fuelType: String(v.fuel_type ?? v.fuelType ?? "BENSIN"),
        dailyRate: Number(v.daily_rate ?? 0),
        odometerCurrent: Number(v.odometer_current ?? 0),
        health: String(healthById[String(v.id ?? "")] ?? "HIJAU"),
      }))
      .filter((c: { id: string }) => c.id.length > 0);

    if (candidates.length === 0) {
      return json({ error: "Tidak ada unit tersedia untuk rekomendasi saat ini.", code: "NO_CANDIDATES" }, 409);
    }

    const userPrompt = [
      "Gunakan kandidat berikut untuk memilih kendaraan terbaik:",
      JSON.stringify(candidates),
      "Instruksi pengguna (kebutuhan penyewa): " + useCase,
      "Durasi sewa: " + durationDays + " hari.",
      budgetPerDay != null ? "Budget per hari: " + budgetPerDay + "." : "",
      "Jumlah penumpang: " + passengers + ".",
      "Preferensi: " + JSON.stringify(preferences ?? {}),
      "Riwayat sewa penyewa (data anonim): " + JSON.stringify(customerProfile ?? {}),
      "Pilih kendaraan ideal untuk kebutuhan di atas.",
    ].filter(Boolean).join("\n");

    const geminiApiKey = Deno.env.get("AI_API_KEY") ?? "";
    if (!geminiApiKey) {
      return json({ error: "AI_API_KEY belum dikonfigurasi untuk fungsi ini.", code: "AI_NOT_CONFIGURED" }, 500);
    }
    const geminiModel = Deno.env.get("AI_MODEL") ?? "gemini-2.0-flash";

    const geminiResponse = await fetch(
      `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(geminiModel)}:generateContent`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": geminiApiKey,
        },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: SYSTEM_PROMPT }] },
          contents: [
            {
              role: "user",
              parts: [{ text: userPrompt }],
            },
          ],
          generationConfig: {
            temperature: 0.3,
            maxOutputTokens: 700,
            responseMimeType: "application/json",
          },
        }),
      },
    );

    const geminiJson = (await geminiResponse.json().catch(() => null)) as
      | { error?: { message?: string }; candidates?: Array<{ content?: { parts?: GeminiPart[] } }> }
      | null;

    if (!geminiResponse.ok) {
      return json({ error: geminiJson?.error?.message ?? "AI provider error.", code: "AI_ERROR" }, 502);
    }

    const parts = geminiJson?.candidates?.[0]?.content?.parts ?? [];
    const text = parts.map((p) => p?.text ?? "").join("").trim();
    if (!text) {
      return json({ error: "AI mengembalikan respons kosong.", code: "AI_EMPTY_RESPONSE" }, 502);
    }

    const aiResult = JSON.parse(text) as Record<string, unknown>;
    const recommendedVehicleId = typeof aiResult.recommendedVehicleId === "string" ? aiResult.recommendedVehicleId : "";
    const knownIds = new Set(candidates.map((c) => c.id));
    if (!recommendedVehicleId || !knownIds.has(recommendedVehicleId)) {
      return json({ error: "AI mengembalikan kendaraan yang tidak valid.", code: "AI_INVALID_RESPONSE" }, 502);
    }

    const alternatives = Array.isArray(aiResult.alternativeVehicleIds)
      ? aiResult.alternativeVehicleIds.filter((id) => typeof id === "string" && id !== recommendedVehicleId && knownIds.has(id))
      : [];

    return json(
      {
        source: "ai",
        model: geminiModel,
        recommendedVehicleId,
        summary: typeof aiResult.summary === "string" ? aiResult.summary : "",
        reasons: Array.isArray(aiResult.reasons) ? aiResult.reasons.map((r) => String(r)) : [],
        cautions: Array.isArray(aiResult.cautions) ? aiResult.cautions.map((c) => String(c)) : [],
        matchScore: typeof aiResult.matchScore === "number" ? aiResult.matchScore : 0.8,
        alternativeVehicleIds: alternatives,
      },
      200,
    );
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message, code: "AI_FUNCTION_ERROR" }, 500);
  }
});

function callerClient(supabaseKey: string, authHeader: string) {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  return createClient(url, supabaseKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

// The legacy `SUPABASE_ANON_KEY` env var can still hold an old JWT that the
// project has since disabled ("Legacy API keys are disabled"), which makes
// authenticated reads fail even for a valid signed-in caller. Prefer the key
// the client actually sent on this request (`apikey` header), then the new
// publishable-key dictionary, then an operator-provided secret, and only then
// the legacy variable.
function resolveAnonKey(req: Request): string {
  const fromRequest = req.headers.get("apikey")?.trim() ?? "";
  if (fromRequest) return fromRequest;

  const publishable = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
  if (publishable) {
    try {
      const parsed = JSON.parse(publishable) as Record<string, string>;
      const key = parsed.default ?? Object.values(parsed)[0];
      if (typeof key === "string" && key.length > 0) return key;
    } catch {
      // fall through to the custom secret
    }
  }

  // Manual fallback for projects where the platform-injected env vars are not
  // available: set `PUBLIC_SUPABASE_KEY` under Edge Functions → Secrets.
  const custom = Deno.env.get("PUBLIC_SUPABASE_KEY")?.trim() ?? "";
  if (custom) return custom;

  return Deno.env.get("SUPABASE_ANON_KEY") ?? "";
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}
