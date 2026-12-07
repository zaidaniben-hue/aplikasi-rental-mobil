// Supabase Edge Function: checkout-rental
//
// Thin wrapper around the authoritative PostgreSQL `checkout_rental` RPC.
// Status transitions, odometer/fuel validation, the CHECK_OUT inspection and
// the vehicle/rental updates happen atomically in the database.
//
// SECURITY: never uses the service-role key; the caller's JWT is forwarded.

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

interface CheckoutPayload {
  rentalId: string;
  odometerStart: number;
  fuelLevel: number; // 1 to 8
  bodyDefects?: Array<Record<string, unknown>>;
  notes?: string;
  photoUrls?: string[];
  depositReceived?: number;
  paymentMethod?: string;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function callerClient(req: Request) {
  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const authHeader = req.headers.get("Authorization") ?? "";
  return createClient(url, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  try {
    const supabaseClient = callerClient(req);
    const { data: authData, error: authErr } = await supabaseClient.auth.getUser();
    if (authErr || !authData.user) {
      return json({ error: "Autentikasi diperlukan untuk memproses check-out." }, 401);
    }

    const body: CheckoutPayload = await req.json();
    const {
      rentalId,
      odometerStart,
      fuelLevel,
      bodyDefects = [],
      notes,
      photoUrls = [],
      depositReceived,
      paymentMethod,
    } = body;

    if (!rentalId || odometerStart === undefined || !fuelLevel) {
      return json({
        error: "Missing required parameters (rentalId, odometerStart, fuelLevel)",
      }, 400);
    }

    const { data, error } = await supabaseClient.rpc("checkout_rental", {
      p_rental_id: rentalId,
      p_odometer_start: odometerStart,
      p_fuel_level: fuelLevel,
      p_defects: bodyDefects,
      p_notes: notes ?? null,
      p_photo_urls: photoUrls,
      p_deposit_received: depositReceived ?? null,
      p_payment_method: paymentMethod ?? null,
    });

    if (error) {
      return json({ error: error.message }, 400);
    }

    return json({
      success: true,
      message: "Serah terima unit (check-out) diproses oleh server.",
      ...(data as Record<string, unknown>),
    });
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});
