-- ============================================================
-- SOLO LECTURA. Correr ANTES de migrations/2026-12-10_01_last_minute_bookings.sql.
-- Pegar completo en Supabase Dashboard > SQL Editor. Resultado único (seccion, objeto, detalle).
--
--  1_triggers_bookings     : todos los triggers sobre bookings y time_blocks. Deben aparecer
--                            bookings_guard, bookings_sync_count, bookings_sync_count_insert,
--                            bookings_updated_at y el webhook a n8n. La migración no crea, borra
--                            ni modifica ninguno.
--  2_funciones_http        : funciones que llaman a pg_net / supabase_functions (el webhook).
--                            En detalle: tabla, momento y eventos del trigger que la usa.
--  3_codigo_webhook        : código de esas funciones, para revisar a mano qué columnas o estados
--                            lee. La migración no cambia columnas ni estados de bookings: la RPC
--                            sigue insertando 'approved' (o reactivando una cancelada con UPDATE).
--  4_politicas_bookings    : políticas RLS de bookings. La migración borra solo
--                            "Cliente crea sus reservas"; las de admin y lectura quedan.
--  5_precondiciones        : la migración aborta si alguna dice *** FALTA ***.
-- ============================================================

WITH
trg AS (
  SELECT c.relname::text AS tabla, t.tgname::text AS trigger_name, p.oid AS fn_oid,
         p.proname::text AS funcion, n.nspname::text AS esquema_fn,
         CASE WHEN t.tgtype & 2 = 2 THEN 'BEFORE' WHEN t.tgtype & 64 = 64 THEN 'INSTEAD OF' ELSE 'AFTER' END
         || ' ' || concat_ws(' OR ',
              CASE WHEN t.tgtype & 4  = 4  THEN 'INSERT' END,
              CASE WHEN t.tgtype & 8  = 8  THEN 'DELETE' END,
              CASE WHEN t.tgtype & 16 = 16 THEN 'UPDATE' END,
              CASE WHEN t.tgtype & 32 = 32 THEN 'TRUNCATE' END)
         || CASE WHEN t.tgtype & 1 = 1 THEN ' FOR EACH ROW' ELSE ' FOR EACH STATEMENT' END
         || CASE WHEN t.tgenabled = 'D' THEN '  (DESHABILITADO)' ELSE '' END AS cuando
  FROM pg_trigger t
  JOIN pg_class c ON c.oid = t.tgrelid
  JOIN pg_proc p ON p.oid = t.tgfoid
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE NOT t.tgisinternal
    AND t.tgrelid IN ('public.bookings'::regclass, 'public.time_blocks'::regclass)
),
http_fns AS (
  SELECT p.oid, n.nspname::text AS esquema, p.proname::text AS funcion, p.prosrc
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'net', 'supabase_functions', 'extensions')
    AND (p.prosrc ILIKE '%net.http_%' OR p.prosrc ILIKE '%supabase_functions.http_request%')
)

SELECT '1_triggers_bookings' AS seccion, tabla || '.' || trigger_name AS objeto,
       cuando || '  →  ' || esquema_fn || '.' || funcion AS detalle
FROM trg

UNION ALL
-- Database Webhooks del Dashboard usan supabase_functions.http_request directo en el trigger.
SELECT '2_funciones_http', COALESCE(t.tabla || '.' || t.trigger_name, '(sin trigger en bookings/time_blocks)'),
       h.esquema || '.' || h.funcion || COALESCE('  ' || t.cuando, '')
FROM http_fns h
LEFT JOIN trg t ON t.fn_oid = h.oid
UNION ALL
SELECT '2_funciones_http', t.tabla || '.' || t.trigger_name, 'Database Webhook del Dashboard  ' || t.cuando
FROM trg t WHERE t.esquema_fn = 'supabase_functions'

UNION ALL
SELECT '3_codigo_webhook', esquema || '.' || funcion, prosrc
FROM http_fns

UNION ALL
SELECT '4_politicas_bookings', policyname::text,
       cmd::text || '  roles=' || array_to_string(roles, ',')
       || COALESCE('  USING ' || qual, '') || COALESCE('  CHECK ' || with_check, '')
FROM pg_policies
WHERE schemaname = 'public' AND tablename = 'bookings'

UNION ALL
SELECT '5_precondiciones', 'bookings_guard reconoce app.rebooking (migración 2026-10-20)',
       CASE WHEN EXISTS (SELECT 1 FROM pg_proc WHERE oid = 'public.bookings_guard'::regproc
                         AND prosrc LIKE '%app.rebooking%')
            THEN 'OK' ELSE '*** FALTA *** aplicar antes 2026-10-20_01_rebook_cancelled_booking.sql' END
UNION ALL
-- La RPC es SECURITY DEFINER: si su dueño es el dueño de bookings y no hay FORCE RLS, inserta
-- sin depender de ninguna política de cliente, y se puede borrar "Cliente crea sus reservas".
SELECT '5_precondiciones', 'book_time_block puede insertar sin la política del cliente',
       CASE WHEN (SELECT p.proowner = c.relowner AND NOT c.relforcerowsecurity AND p.prosecdef
                  FROM pg_proc p, pg_class c
                  WHERE p.oid = 'public.book_time_block(uuid)'::regprocedure
                    AND c.oid = 'public.bookings'::regclass)
            THEN 'OK' ELSE '*** FALTA *** (dueño distinto, FORCE RLS o no es SECURITY DEFINER)' END
UNION ALL
SELECT '5_precondiciones', 'book_time_block devuelve uuid',
       CASE WHEN (SELECT prorettype = 'uuid'::regtype FROM pg_proc
                  WHERE oid = 'public.book_time_block(uuid)'::regprocedure)
            THEN 'OK' ELSE '*** FALTA ***' END

ORDER BY 1, 2;
