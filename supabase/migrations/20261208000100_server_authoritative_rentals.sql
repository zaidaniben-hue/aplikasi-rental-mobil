-- ============================================================================
-- RENTDESK - STEP 2B: SERVER-AUTHORITATIVE RENTAL PRICING & SETTLEMENT
-- Target: Supabase (PostgreSQL 15+)
--
-- WHY THIS FILE EXISTS
-- Before this migration, rental pricing / checkout / check-in math existed in
-- three places: Dart (`AppState`), SQL helpers, and TypeScript Edge Functions.
-- The client also wrote directly to `rentals` and `inspections`, so a modified
-- client could forge daily rates, totals, timestamps, and settlement amounts.
--
-- This migration makes PostgreSQL the single source of truth:
--   * `create_booking(...)`  - validates blacklist / availability / vehicle rate
--   * `checkout_rental(...)` - validates odometer/fuel and creates CHECK_OUT
--   * `checkin_rental(...)`  - computes overtime, fuel, damage and settlement
--
-- All three are SECURITY DEFINER functions that explicitly re-check
-- `owner_id = auth.uid()` on every row they touch. Direct client INSERT/UPDATE/
-- DELETE on `rentals` and `inspections` is revoked so the RPCs cannot be
-- bypassed. SELECT remains available (still protected by owner-only RLS).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. IDEMPOTENCY COLUMN
-- ----------------------------------------------------------------------------
ALTER TABLE public.rentals
    ADD COLUMN IF NOT EXISTS client_request_id UUID;

CREATE UNIQUE INDEX IF NOT EXISTS uq_rentals_owner_client_request
    ON public.rentals(owner_id, client_request_id)
    WHERE client_request_id IS NOT NULL;

-- ----------------------------------------------------------------------------
-- 2. CREATE BOOKING
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_booking(
    p_customer_id UUID,
    p_vehicle_id UUID,
    p_start_time TIMESTAMPTZ,
    p_planned_end_time TIMESTAMPTZ,
    p_down_payment NUMERIC DEFAULT 0,
    p_deposit_amount NUMERIC DEFAULT 0,
    p_notes TEXT DEFAULT NULL,
    p_client_request_id UUID DEFAULT NULL,
    p_rental_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_customer public.customers%ROWTYPE;
    v_vehicle public.vehicles%ROWTYPE;
    v_rental public.rentals%ROWTYPE;
    v_rental_id UUID;
    v_duration_days INTEGER;
    v_daily_rate NUMERIC(12, 2);
    v_base_amount NUMERIC(12, 2);
    v_down NUMERIC(12, 2);
    v_deposit NUMERIC(12, 2);
    v_tx_code TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Autentikasi diperlukan untuk membuat reservasi.'
            USING ERRCODE = '28000';
    END IF;

    IF p_start_time IS NULL OR p_planned_end_time IS NULL
       OR p_planned_end_time <= p_start_time THEN
        RAISE EXCEPTION 'Waktu selesai harus lebih besar dari waktu mulai.'
            USING ERRCODE = '22023';
    END IF;

    -- Idempotent replay: the same request id or the same pre-generated rental id
    -- returns the already-created booking instead of double-charging the customer.
    IF p_client_request_id IS NOT NULL THEN
        SELECT * INTO v_rental
        FROM public.rentals
        WHERE owner_id = v_uid AND client_request_id = p_client_request_id
        LIMIT 1;
        IF FOUND THEN
            RETURN jsonb_build_object(
                'success', TRUE,
                'idempotent', TRUE,
                'rental', to_jsonb(v_rental)
            );
        END IF;
    END IF;

    IF p_rental_id IS NOT NULL THEN
        SELECT * INTO v_rental
        FROM public.rentals
        WHERE id = p_rental_id AND owner_id = v_uid;
        IF FOUND THEN
            RETURN jsonb_build_object(
                'success', TRUE,
                'idempotent', TRUE,
                'rental', to_jsonb(v_rental)
            );
        END IF;
    END IF;

    SELECT * INTO v_customer
    FROM public.customers
    WHERE id = p_customer_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pelanggan tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_customer.is_blacklisted THEN
        RAISE EXCEPTION 'DITOLAK: Pelanggan terdaftar dalam Daftar Hitam (Blacklist). Alasan: %',
            COALESCE(v_customer.blacklist_reason, 'Tidak ada alasan khusus')
            USING ERRCODE = 'P0001';
    END IF;

    SELECT * INTO v_vehicle
    FROM public.vehicles
    WHERE id = p_vehicle_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unit kendaraan tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_vehicle.is_active = FALSE
       OR v_vehicle.status IN ('TIDAK_AKTIF', 'PERAWATAN') THEN
        RAISE EXCEPTION 'Unit kendaraan sedang tidak tersedia untuk disewa (status %).',
            v_vehicle.status
            USING ERRCODE = 'P0001';
    END IF;

    IF NOT public.check_vehicle_availability(
        p_vehicle_id,
        p_start_time,
        p_planned_end_time,
        NULL
    ) THEN
        RAISE EXCEPTION 'KONFLIK JADWAL: Unit kendaraan sudah dibooking/disewa atau dalam jadwal servis pada rentang tanggal tersebut.'
            USING ERRCODE = 'P0001';
    END IF;

    -- Duration is derived from exact timestamps (ceil), fixing the old
    -- `inHours / 24` truncation that undercharged short-but-crossing rentals.
    v_duration_days := GREATEST(
        1,
        CEIL(EXTRACT(EPOCH FROM (p_planned_end_time - p_start_time)) / 86400.0)::INTEGER
    );
    v_daily_rate := v_vehicle.daily_rate;
    v_base_amount := v_duration_days * v_daily_rate;

    v_down := GREATEST(0, COALESCE(p_down_payment, 0));
    v_deposit := GREATEST(0, COALESCE(p_deposit_amount, 0));

    v_rental_id := COALESCE(p_rental_id, gen_random_uuid());
    v_tx_code := 'RNT-'
        || TO_CHAR(p_start_time AT TIME ZONE 'UTC', 'YYYYMMDD')
        || '-'
        || UPPER(SUBSTRING(REPLACE(gen_random_uuid()::text, '-', ''), 1, 8));

    BEGIN
        INSERT INTO public.rentals (
            id, transaction_code, vehicle_id, customer_id,
            start_time, planned_end_time, daily_rate, duration_days,
            base_amount, total_amount, deposit_amount, down_payment,
            payment_method, payment_status, rental_status, notes,
            handled_by, owner_id, client_request_id
        ) VALUES (
            v_rental_id, v_tx_code, p_vehicle_id, p_customer_id,
            p_start_time, p_planned_end_time, v_daily_rate, v_duration_days,
            v_base_amount, v_base_amount, v_deposit, v_down,
            'TRANSFER',
            CASE WHEN v_down > 0 THEN 'DOWN_PAYMENT' ELSE 'PENDING' END,
            'BOOKED', p_notes, v_uid, v_uid, p_client_request_id
        )
        RETURNING * INTO v_rental;
    EXCEPTION WHEN unique_violation THEN
        -- Another concurrent request won the race. Return its booking.
        IF p_client_request_id IS NOT NULL THEN
            SELECT * INTO v_rental
            FROM public.rentals
            WHERE owner_id = v_uid AND client_request_id = p_client_request_id
            LIMIT 1;
            IF FOUND THEN
                RETURN jsonb_build_object(
                    'success', TRUE,
                    'idempotent', TRUE,
                    'rental', to_jsonb(v_rental)
                );
            END IF;
        END IF;
        RAISE;
    END;

    -- If pickup is within 24 hours, reserve the unit visually.
    IF p_start_time <= NOW() + INTERVAL '24 hours'
       AND v_vehicle.status = 'TERSEDIA' THEN
        UPDATE public.vehicles
        SET status = 'BOOKING', updated_at = NOW()
        WHERE id = p_vehicle_id
          AND owner_id = v_uid
          AND status = 'TERSEDIA';
    END IF;

    INSERT INTO public.audit_logs (
        owner_id, table_name, record_id, action, performed_by, new_data
    ) VALUES (
        v_uid, 'rentals', v_rental.id, 'INSERT', v_uid,
        jsonb_build_object(
            'transaction_code', v_rental.transaction_code,
            'total_amount', v_rental.total_amount,
            'duration_days', v_rental.duration_days
        )
    );

    RETURN jsonb_build_object(
        'success', TRUE,
        'idempotent', FALSE,
        'rental', to_jsonb(v_rental)
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 3. CHECK-OUT
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.checkout_rental(
    p_rental_id UUID,
    p_odometer_start INTEGER,
    p_fuel_level INTEGER,
    p_defects JSONB DEFAULT '[]'::jsonb,
    p_notes TEXT DEFAULT NULL,
    p_photo_urls TEXT[] DEFAULT ARRAY[]::TEXT[],
    p_deposit_received NUMERIC DEFAULT NULL,
    p_payment_method TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_rental public.rentals%ROWTYPE;
    v_vehicle public.vehicles%ROWTYPE;
    v_inspection public.inspections%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Autentikasi diperlukan untuk memproses check-out.'
            USING ERRCODE = '28000';
    END IF;

    SELECT * INTO v_rental
    FROM public.rentals
    WHERE id = p_rental_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaksi sewa tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT * INTO v_vehicle
    FROM public.vehicles
    WHERE id = v_rental.vehicle_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unit kendaraan tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Idempotent replay: a re-sent offline operation returns the existing state.
    IF v_rental.rental_status = 'ACTIVE' THEN
        SELECT * INTO v_inspection
        FROM public.inspections
        WHERE rental_id = p_rental_id
          AND owner_id = v_uid
          AND type = 'CHECK_OUT'
        ORDER BY created_at DESC
        LIMIT 1;

        RETURN jsonb_build_object(
            'success', TRUE,
            'idempotent', TRUE,
            'rental', to_jsonb(v_rental),
            'inspection', CASE WHEN v_inspection.id IS NULL THEN NULL ELSE to_jsonb(v_inspection) END
        );
    END IF;

    IF v_rental.rental_status IN ('COMPLETED', 'CANCELLED') THEN
        RAISE EXCEPTION 'Transaksi tidak dapat di-checkout karena status %.',
            v_rental.rental_status
            USING ERRCODE = 'P0001';
    END IF;

    IF v_rental.rental_status NOT IN ('DRAFT', 'BOOKED') THEN
        RAISE EXCEPTION 'Transaksi berstatus % tidak dapat di-checkout.',
            v_rental.rental_status
            USING ERRCODE = 'P0001';
    END IF;

    IF p_odometer_start IS NULL OR p_odometer_start < 0 THEN
        RAISE EXCEPTION 'Odometer awal tidak valid.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fuel_level IS NULL OR p_fuel_level < 1 OR p_fuel_level > 8 THEN
        RAISE EXCEPTION 'Level bahan bakar harus berada pada skala 1/8 hingga 8/8.'
            USING ERRCODE = '22023';
    END IF;

    IF p_odometer_start < v_vehicle.odometer_current THEN
        RAISE EXCEPTION 'Odometer awal (% km) tidak boleh lebih kecil dari odometer terakhir (% km).',
            p_odometer_start, v_vehicle.odometer_current
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.inspections (
        rental_id, vehicle_id, owner_id, type, odometer, fuel_level,
        body_defects, notes, inspector_id, photo_urls
    ) VALUES (
        p_rental_id, v_rental.vehicle_id, v_uid, 'CHECK_OUT',
        p_odometer_start, p_fuel_level,
        COALESCE(p_defects, '[]'::jsonb),
        COALESCE(NULLIF(p_notes, ''), 'Inspeksi serah terima check-out'),
        v_uid, COALESCE(p_photo_urls, ARRAY[]::TEXT[])
    )
    RETURNING * INTO v_inspection;

    UPDATE public.vehicles
    SET status = 'DISEWA',
        odometer_current = p_odometer_start,
        updated_at = NOW()
    WHERE id = v_rental.vehicle_id AND owner_id = v_uid;

    UPDATE public.rentals
    SET rental_status = 'ACTIVE',
        deposit_amount = CASE
            WHEN p_deposit_received IS NOT NULL AND p_deposit_received > 0
                THEN p_deposit_received
            ELSE deposit_amount
        END,
        payment_method = COALESCE(NULLIF(p_payment_method, ''), payment_method),
        updated_at = NOW()
    WHERE id = p_rental_id AND owner_id = v_uid
    RETURNING * INTO v_rental;

    INSERT INTO public.audit_logs (
        owner_id, table_name, record_id, action, performed_by, new_data
    ) VALUES (
        v_uid, 'rentals', v_rental.id, 'CHECK_OUT', v_uid,
        jsonb_build_object(
            'odometer_start', p_odometer_start,
            'fuel_level', p_fuel_level,
            'inspection_id', v_inspection.id
        )
    );

    RETURN jsonb_build_object(
        'success', TRUE,
        'idempotent', FALSE,
        'rental', to_jsonb(v_rental),
        'inspection', to_jsonb(v_inspection)
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. CHECK-IN & SETTLEMENT
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.checkin_rental(
    p_rental_id UUID,
    p_odometer_end INTEGER,
    p_fuel_level_end INTEGER,
    p_actual_end_time TIMESTAMPTZ DEFAULT NOW(),
    p_defects JSONB DEFAULT '[]'::jsonb,
    p_damage_fee NUMERIC DEFAULT 0,
    p_fuel_cost_per_bar NUMERIC DEFAULT 35000,
    p_notes TEXT DEFAULT NULL,
    p_photo_urls TEXT[] DEFAULT ARRAY[]::TEXT[],
    p_vehicle_needs_maintenance BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_rental public.rentals%ROWTYPE;
    v_vehicle public.vehicles%ROWTYPE;
    v_checkout public.inspections%ROWTYPE;
    v_inspection public.inspections%ROWTYPE;
    v_start_odo INTEGER;
    v_start_fuel INTEGER;
    v_diff_minutes NUMERIC;
    v_overtime_hours NUMERIC(6, 2) := 0;
    v_overtime_fee NUMERIC(12, 2) := 0;
    v_fuel_diff INTEGER := 0;
    v_fuel_fee NUMERIC(12, 2) := 0;
    v_damage_fee NUMERIC(12, 2) := 0;
    v_total NUMERIC(12, 2);
    v_prepaid NUMERIC(12, 2);
    v_net_due NUMERIC(12, 2);
    v_refund NUMERIC(12, 2) := 0;
    v_new_status vehicle_status;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Autentikasi diperlukan untuk memproses check-in.'
            USING ERRCODE = '28000';
    END IF;

    IF p_actual_end_time IS NULL THEN
        RAISE EXCEPTION 'Waktu pengembalian tidak valid.'
            USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_rental
    FROM public.rentals
    WHERE id = p_rental_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaksi sewa tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT * INTO v_vehicle
    FROM public.vehicles
    WHERE id = v_rental.vehicle_id AND owner_id = v_uid;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unit kendaraan tidak ditemukan pada akun ini.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Idempotent replay: return the stored settlement instead of charging twice.
    IF v_rental.rental_status = 'COMPLETED' THEN
        SELECT * INTO v_inspection
        FROM public.inspections
        WHERE rental_id = p_rental_id
          AND owner_id = v_uid
          AND type = 'CHECK_IN'
        ORDER BY created_at DESC
        LIMIT 1;

        RETURN jsonb_build_object(
            'success', TRUE,
            'idempotent', TRUE,
            'settlement', jsonb_build_object(
                'transactionCode', v_rental.transaction_code,
                'durationDays', v_rental.duration_days,
                'baseAmount', v_rental.base_amount,
                'overtimeHours', v_rental.overtime_hours,
                'overtimeFee', v_rental.overtime_fee,
                'fuelShortfallBars', 0,
                'fuelFee', v_rental.fuel_fee,
                'damageFee', v_rental.damage_fee,
                'totalAmount', v_rental.total_amount,
                'downPayment', v_rental.down_payment,
                'depositAmount', v_rental.deposit_amount,
                'refundDeposit', v_rental.refund_deposit,
                'netDueFromCustomer', GREATEST(
                    0,
                    v_rental.total_amount
                    - v_rental.down_payment
                    - v_rental.deposit_amount
                ),
                'newVehicleStatus', v_vehicle.status
            ),
            'rental', to_jsonb(v_rental),
            'inspection', CASE WHEN v_inspection.id IS NULL THEN NULL ELSE to_jsonb(v_inspection) END
        );
    END IF;

    IF v_rental.rental_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Pengembalian hanya dapat diproses untuk sewa berstatus AKTIF (status saat ini: %).',
            v_rental.rental_status
            USING ERRCODE = 'P0001';
    END IF;

    IF p_odometer_end IS NULL OR p_odometer_end < 0 THEN
        RAISE EXCEPTION 'Odometer akhir tidak valid.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fuel_level_end IS NULL OR p_fuel_level_end < 1 OR p_fuel_level_end > 8 THEN
        RAISE EXCEPTION 'Level bahan bakar harus berada pada skala 1/8 hingga 8/8.'
            USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_checkout
    FROM public.inspections
    WHERE rental_id = p_rental_id
      AND owner_id = v_uid
      AND type = 'CHECK_OUT'
    ORDER BY created_at DESC
    LIMIT 1;

    IF FOUND THEN
        v_start_odo := v_checkout.odometer;
        v_start_fuel := v_checkout.fuel_level;
    ELSE
        v_start_odo := v_vehicle.odometer_current;
        v_start_fuel := 8;
    END IF;

    IF p_odometer_end < v_start_odo THEN
        RAISE EXCEPTION 'Odometer akhir (% km) tidak boleh lebih kecil dari odometer awal (% km).',
            p_odometer_end, v_start_odo
            USING ERRCODE = '22023';
    END IF;

    v_diff_minutes := EXTRACT(EPOCH FROM (p_actual_end_time - v_rental.planned_end_time)) / 60.0;

    IF v_diff_minutes > 60 THEN
        v_overtime_hours := CEIL((v_diff_minutes - 60) / 60.0);
        IF v_overtime_hours > 5 THEN
            v_overtime_fee := v_rental.daily_rate;
        ELSE
            v_overtime_fee := v_overtime_hours * (v_rental.daily_rate * 0.10);
        END IF;
    END IF;

    v_fuel_diff := GREATEST(0, v_start_fuel - p_fuel_level_end);
    v_fuel_fee := v_fuel_diff * GREATEST(0, COALESCE(p_fuel_cost_per_bar, 35000));
    v_damage_fee := GREATEST(0, COALESCE(p_damage_fee, 0));

    v_total := v_rental.base_amount + v_overtime_fee + v_fuel_fee + v_damage_fee;
    v_prepaid := COALESCE(v_rental.down_payment, 0) + COALESCE(v_rental.deposit_amount, 0);
    v_net_due := v_total - v_prepaid;

    IF v_net_due < 0 THEN
        v_refund := ABS(v_net_due);
        v_net_due := 0;
    END IF;

    v_new_status := CASE
        WHEN COALESCE(p_vehicle_needs_maintenance, FALSE)
             OR v_damage_fee > 500000
            THEN 'PERAWATAN'::vehicle_status
        ELSE 'TERSEDIA'::vehicle_status
    END;

    INSERT INTO public.inspections (
        rental_id, vehicle_id, owner_id, type, odometer, fuel_level,
        body_defects, notes, inspector_id, photo_urls
    ) VALUES (
        p_rental_id, v_rental.vehicle_id, v_uid, 'CHECK_IN',
        p_odometer_end, p_fuel_level_end,
        COALESCE(p_defects, '[]'::jsonb),
        COALESCE(NULLIF(p_notes, ''), 'Inspeksi pengembalian check-in'),
        v_uid, COALESCE(p_photo_urls, ARRAY[]::TEXT[])
    )
    RETURNING * INTO v_inspection;

    UPDATE public.rentals
    SET actual_end_time = p_actual_end_time,
        overtime_hours = v_overtime_hours,
        overtime_fee = v_overtime_fee,
        fuel_fee = v_fuel_fee,
        damage_fee = v_damage_fee,
        total_amount = v_total,
        refund_deposit = v_refund,
        rental_status = 'COMPLETED',
        payment_status = CASE WHEN v_net_due = 0 THEN 'PAID' ELSE 'SETTLEMENT_REQUIRED' END,
        updated_at = NOW()
    WHERE id = p_rental_id AND owner_id = v_uid
    RETURNING * INTO v_rental;

    UPDATE public.vehicles
    SET odometer_current = GREATEST(odometer_current, p_odometer_end),
        status = v_new_status,
        updated_at = NOW()
    WHERE id = v_rental.vehicle_id AND owner_id = v_uid;

    INSERT INTO public.audit_logs (
        owner_id, table_name, record_id, action, performed_by, new_data
    ) VALUES (
        v_uid, 'rentals', v_rental.id, 'CHECK_IN', v_uid,
        jsonb_build_object(
            'odometer_end', p_odometer_end,
            'overtime_fee', v_overtime_fee,
            'fuel_fee', v_fuel_fee,
            'damage_fee', v_damage_fee,
            'total_amount', v_total,
            'refund_deposit', v_refund,
            'inspection_id', v_inspection.id
        )
    );

    RETURN jsonb_build_object(
        'success', TRUE,
        'idempotent', FALSE,
        'settlement', jsonb_build_object(
            'transactionCode', v_rental.transaction_code,
            'durationDays', v_rental.duration_days,
            'baseAmount', v_rental.base_amount,
            'overtimeHours', v_overtime_hours,
            'overtimeFee', v_overtime_fee,
            'fuelShortfallBars', v_fuel_diff,
            'fuelFee', v_fuel_fee,
            'damageFee', v_damage_fee,
            'totalAmount', v_total,
            'downPayment', v_rental.down_payment,
            'depositAmount', v_rental.deposit_amount,
            'refundDeposit', v_refund,
            'netDueFromCustomer', v_net_due,
            'newVehicleStatus', v_new_status
        ),
        'rental', to_jsonb(v_rental),
        'inspection', to_jsonb(v_inspection)
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. LOCK DOWN DIRECT WRITES
-- The RPCs above are the only supported write path for rentals and inspections.
-- SELECT stays available and is still constrained by the owner-only RLS policy.
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON TABLE public.rentals FROM anon';
        EXECUTE 'REVOKE ALL ON TABLE public.inspections FROM anon';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        EXECUTE 'REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.rentals FROM authenticated';
        EXECUTE 'REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.inspections FROM authenticated';
        EXECUTE 'GRANT SELECT ON TABLE public.rentals TO authenticated';
        EXECUTE 'GRANT SELECT ON TABLE public.inspections TO authenticated';
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 6. FUNCTION EXECUTE GRANTS
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.create_booking(UUID, UUID, TIMESTAMPTZ, TIMESTAMPTZ, NUMERIC, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.checkout_rental(UUID, INTEGER, INTEGER, JSONB, TEXT, TEXT[], NUMERIC, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.checkin_rental(UUID, INTEGER, INTEGER, TIMESTAMPTZ, JSONB, NUMERIC, NUMERIC, TEXT, TEXT[], BOOLEAN) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.create_booking(UUID, UUID, TIMESTAMPTZ, TIMESTAMPTZ, NUMERIC, NUMERIC, TEXT, UUID, UUID) FROM anon';
        EXECUTE 'REVOKE ALL ON FUNCTION public.checkout_rental(UUID, INTEGER, INTEGER, JSONB, TEXT, TEXT[], NUMERIC, TEXT) FROM anon';
        EXECUTE 'REVOKE ALL ON FUNCTION public.checkin_rental(UUID, INTEGER, INTEGER, TIMESTAMPTZ, JSONB, NUMERIC, NUMERIC, TEXT, TEXT[], BOOLEAN) FROM anon';
    END IF;
END $$;

GRANT EXECUTE ON FUNCTION public.create_booking(UUID, UUID, TIMESTAMPTZ, TIMESTAMPTZ, NUMERIC, NUMERIC, TEXT, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.checkout_rental(UUID, INTEGER, INTEGER, JSONB, TEXT, TEXT[], NUMERIC, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.checkin_rental(UUID, INTEGER, INTEGER, TIMESTAMPTZ, JSONB, NUMERIC, NUMERIC, TEXT, TEXT[], BOOLEAN) TO authenticated, service_role;
