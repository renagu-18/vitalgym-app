-- ============================================================
-- 01 · Reservas de último minuto
-- NO APLICADA. Correr en el SQL Editor de Supabase.
-- ANTES: diagnostics/09_bookings_triggers.sql, con 5_precondiciones todo en OK.
-- Idempotente. Reversa al final (comentada). No borra datos.
--
-- Regla (la misma vive en src/lib/booking-rules.ts para la UI; la que manda es esta):
--   regular      faltan 12 h o más y hay cupo.
--   last_minute  faltan menos de 12 h y 2 h o más, y el bloque tiene entre 1 y max_capacity − 1
--                reservas confirmadas (current_count).
--   el resto se bloquea: ya empezó, faltan menos de 2 h, bloque vacío con menos de 12 h, o lleno.
-- Las horas se miden como diferencia entre timestamptz, que es exacta en cualquier zona (incluido
-- el cambio de horario de America/Santiago).
--
-- Qué NO cambia:
--   · bookings_guard, sync_block_count, bookings_updated_at y cualquier trigger de webhook (pg_net /
--     Database Webhooks a n8n): no se crean, borran ni modifican triggers.
--   · bookings: mismas columnas. La RPC sigue insertando 'approved' (aprobación automática) o
--     reactivando con UPDATE la reserva cancelada/rechazada del mismo bloque, igual que antes.
--   · La regla de cancelación (sin costo con 4 h o más) sigue igual para todas las reservas.
--   · El saldo de clases se sigue revisando en la app (requestBooking), no acá.
--
-- Qué cambia:
--   1. booking_window(): la regla en una función.
--   2. book_time_block(): valida la regla con el bloque ya bloqueado (FOR UPDATE), en la misma
--      transacción del INSERT. Dos clientes que piden el último cupo quedan en fila; el segundo ve
--      el current_count ya actualizado. Errores nuevos: VGB01 ya empezó, VGB02 faltan menos de 2 h,
--      VGB03 menos de 12 h con bloque vacío. Se mantienen P0001 (no existe/inactivo), P0002 (lleno)
--      y 23505 (ya tiene reserva).
--   3. Se borra la política "Cliente crea sus reservas": un cliente ya no puede insertar en bookings
--      directo (saltándose la regla), solo vía book_time_block. Admin conserva "Admin gestiona
--      reservas" (FOR ALL), y el SQL Editor no pasa por RLS.
-- ============================================================
BEGIN;

-- La RPC reactiva reservas canceladas con la bandera app.rebooking, que bookings_guard reconoce
-- desde la migración 2026-10-20. Este archivo no toca bookings_guard: si falta, abortar.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = 'public.bookings_guard'::regproc
                 AND prosrc LIKE '%app.rebooking%') THEN
    RAISE EXCEPTION 'bookings_guard no reconoce app.rebooking: aplica antes 2026-10-20_01_rebook_cancelled_booking.sql';
  END IF;
END $$;

-- ── 1. Regla ────────────────────────────────────────────────────────────────
-- Devuelve: regular | last_minute | started | too_soon | empty | full
CREATE OR REPLACE FUNCTION public.booking_window(
  p_start_time    timestamptz,
  p_current_count int,
  p_max_capacity  int,
  p_now           timestamptz DEFAULT now()
)
RETURNS text AS $$
  SELECT CASE
    WHEN p_start_time <= p_now                         THEN 'started'
    WHEN p_current_count >= p_max_capacity             THEN 'full'
    WHEN p_start_time - p_now >= interval '12 hours'   THEN 'regular'
    WHEN p_start_time - p_now <  interval '2 hours'    THEN 'too_soon'
    WHEN p_current_count < 1                           THEN 'empty'
    ELSE 'last_minute'
  END;
$$ LANGUAGE sql STABLE SET search_path = public;

-- ── 2. Reserva atómica ─────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.book_time_block(p_time_block_id uuid)
RETURNS uuid AS $$
DECLARE
  v_uid           uuid := auth.uid();
  v_start_time    timestamptz;
  v_current_count int;
  v_max_capacity  int;
  v_is_active     boolean;
  v_window        text;
  v_booking_id    uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'No autenticado' USING ERRCODE = '42501';
  END IF;

  -- Bloquea la fila: las reservas concurrentes del mismo bloque esperan acá.
  SELECT start_time, current_count, max_capacity, is_active
  INTO v_start_time, v_current_count, v_max_capacity, v_is_active
  FROM public.time_blocks
  WHERE id = p_time_block_id
  FOR UPDATE;

  IF NOT FOUND OR NOT v_is_active THEN
    RAISE EXCEPTION 'Bloque no encontrado o inactivo' USING ERRCODE = 'P0001';
  END IF;

  -- clock_timestamp(): la hora real después de esperar el bloqueo, no la del inicio de la transacción.
  v_window := public.booking_window(v_start_time, v_current_count, v_max_capacity, clock_timestamp());

  IF v_window = 'started' THEN
    RAISE EXCEPTION 'La clase ya comenzó' USING ERRCODE = 'VGB01';
  ELSIF v_window = 'too_soon' THEN
    RAISE EXCEPTION 'Las reservas cierran 2 horas antes de la clase' USING ERRCODE = 'VGB02';
  ELSIF v_window = 'empty' THEN
    RAISE EXCEPTION 'Con menos de 12 horas solo se reserva en bloques que ya tienen alumnos' USING ERRCODE = 'VGB03';
  ELSIF v_window = 'full' THEN
    RAISE EXCEPTION 'Este bloque ya no tiene cupos disponibles' USING ERRCODE = 'P0002';
  END IF;
  -- Acá v_window es 'regular' o 'last_minute'.

  -- Reagendar: reactivar la reserva cancelada/rechazada del mismo cliente y bloque.
  PERFORM set_config('app.rebooking', 'on', true);
  UPDATE public.bookings
  SET status = 'approved', notified_at = now(), reminder_sent = false, rejection_reason = NULL
  WHERE client_id = v_uid
    AND time_block_id = p_time_block_id
    AND status IN ('cancelled', 'rejected')
  RETURNING id INTO v_booking_id;
  PERFORM set_config('app.rebooking', 'off', true);

  IF v_booking_id IS NOT NULL THEN
    RETURN v_booking_id;
  END IF;

  INSERT INTO public.bookings (client_id, time_block_id, status, notified_at)
  VALUES (v_uid, p_time_block_id, 'approved', now())
  RETURNING id INTO v_booking_id;

  RETURN v_booking_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

REVOKE ALL ON FUNCTION public.book_time_block(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.book_time_block(uuid) TO authenticated;

-- ── 3. Sin inserción directa del cliente ───────────────────────────────────
DROP POLICY IF EXISTS "Cliente crea sus reservas" ON public.bookings;

COMMIT;

-- ── Reversa ─────────────────────────────────────────────────────────────────
-- BEGIN;
-- CREATE POLICY "Cliente crea sus reservas" ON public.bookings FOR INSERT WITH CHECK (client_id = auth.uid());
-- GRANT EXECUTE ON FUNCTION public.book_time_block(uuid) TO anon;
-- CREATE OR REPLACE FUNCTION public.book_time_block(p_time_block_id uuid)
-- RETURNS uuid AS $$
-- DECLARE
--   v_current_count int;
--   v_max_capacity  int;
--   v_is_active     boolean;
--   v_booking_id    uuid;
-- BEGIN
--   SELECT current_count, max_capacity, is_active
--   INTO v_current_count, v_max_capacity, v_is_active
--   FROM public.time_blocks
--   WHERE id = p_time_block_id
--   FOR UPDATE;
--   IF NOT FOUND OR NOT v_is_active THEN
--     RAISE EXCEPTION 'Bloque no encontrado o inactivo' USING ERRCODE = 'P0001';
--   END IF;
--   IF v_current_count >= v_max_capacity THEN
--     RAISE EXCEPTION 'Este bloque ya no tiene cupos disponibles' USING ERRCODE = 'P0002';
--   END IF;
--   PERFORM set_config('app.rebooking', 'on', true);
--   UPDATE public.bookings
--   SET status = 'approved', notified_at = now(), reminder_sent = false, rejection_reason = NULL
--   WHERE client_id = auth.uid()
--     AND time_block_id = p_time_block_id
--     AND status IN ('cancelled', 'rejected')
--   RETURNING id INTO v_booking_id;
--   PERFORM set_config('app.rebooking', 'off', true);
--   IF v_booking_id IS NOT NULL THEN
--     RETURN v_booking_id;
--   END IF;
--   INSERT INTO public.bookings (client_id, time_block_id, status, notified_at)
--   VALUES (auth.uid(), p_time_block_id, 'approved', now())
--   RETURNING id INTO v_booking_id;
--   RETURN v_booking_id;
-- END;
-- $$ LANGUAGE plpgsql SECURITY DEFINER;
-- DROP FUNCTION IF EXISTS public.booking_window(timestamptz, int, int, timestamptz);
-- COMMIT;
