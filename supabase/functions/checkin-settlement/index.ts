// Supabase Edge Function: checkin-settlement
//
// Thin wrapper around the authoritative PostgreSQL `checkin_rental` RPC.
// Overtime (60-minute grace, >5h = one full day), fuel shortfall, damage and
// deposit settlement are calculated only in the database.
//
// SECURITY: never uses the service-role key; the caller's JWT is forwarded.

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

interface CheckinPayload {
  rentalId: string;
  odometerEnd: number;
  fuelLevelEnd: number; // 1 to 8
  actualEndTime?: string;
  bodyDefectsEnd?: Array<Record<string, unknown>>;
  damageFeeManual?: number;
  fuelCostPerBar?: number;
  notes?: string;
  photoUrls?: string[];
  vehicleNeedsMaintenance?: boolean;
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
      return json({ error: "Autentikasi diperlukan untuk memproses check-in." }, 401);
    }

    const body: CheckinPayload = await req.json();
    const {
      rentalId,
      odometerEnd,
      fuelLevelEnd,
      actualEndTime = new Date().toISOString(),
      bodyDefectsEnd = [],
      damageFeeManual = 0,
      fuelCostPerBar = 35000,
      notes,
      photoUrls = [],
      vehicleNeedsMaintenance = false,
    } = body;

    if (!rentalId || odometerEnd === undefined || !fuelLevelEnd) {
      return json({
        error: "Missing required parameters (rentalId, odometerEnd, fuelLevelEnd)",
      }, 400);
    }

    const { data, error } = await supabaseClient.rpc("checkin_rental", {
      p_rental_id: rentalId,
      p_odometer_end: odometerEnd,
      p_fuel_level_end: fuelLevelEnd,
      p_actual_end_time: actualEndTime,
      p_defects: bodyDefectsEnd,
      p_damage_fee: damageFeeManual,
      p_fuel_cost_per_bar: fuelCostPerBar,
      p_notes: notes ?? null,
      p_photo_urls: photoUrls,
      p_vehicle_needs_maintenance: vehicleNeedsMaintenance,
    });

    if (error) {
      return json({ error: error.message }, 400);
    }

    return json({
      success: true,
      message: "Pengembalian dan settlement diproses oleh server.",
      ...(data as Record<string, unknown>),
    });
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});
