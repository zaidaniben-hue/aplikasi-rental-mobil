// Supabase Edge Function: validate-and-book
//
// Thin wrapper around the authoritative PostgreSQL `create_booking` RPC.
// Pricing, blacklist checks, availability, transaction codes and idempotency
// live in the database. This function only forwards the validated request with
// the caller's JWT so RLS/ownership still applies.
//
// SECURITY: never uses the service-role key.

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

interface BookingPayload {
  customerId: string;
  vehicleId: string;
  startTime: string; // ISO 8601
  plannedEndTime: string; // ISO 8601
  dailyRate?: number; // ignored: authoritative rate is read from the vehicle row
  downPayment?: number;
  depositAmount?: number;
  notes?: string;
  clientRequestId?: string;
  rentalId?: string;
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
      return json({ error: "Autentikasi diperlukan untuk membuat reservasi." }, 401);
    }

    const body: BookingPayload = await req.json();
    const {
      customerId,
      vehicleId,
      startTime,
      plannedEndTime,
      downPayment = 0,
      depositAmount = 0,
      notes,
      clientRequestId,
      rentalId,
    } = body;

    if (!customerId || !vehicleId || !startTime || !plannedEndTime) {
      return json({
        error: "Missing required parameters (customerId, vehicleId, startTime, plannedEndTime)",
      }, 400);
    }

    const { data, error } = await supabaseClient.rpc("create_booking", {
      p_customer_id: customerId,
      p_vehicle_id: vehicleId,
      p_start_time: startTime,
      p_planned_end_time: plannedEndTime,
      p_down_payment: downPayment,
      p_deposit_amount: depositAmount,
      p_notes: notes ?? null,
      p_client_request_id: clientRequestId ?? null,
      p_rental_id: rentalId ?? null,
    });

    if (error) {
      return json({ error: error.message }, 400);
    }

    return json({
      success: true,
      message: "Reservasi diproses oleh server.",
      ...(data as Record<string, unknown>),
    }, 201);
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    return json({ error: message }, 500);
  }
});
