import type { TimeBlock } from '@/types/database'

// Regla de reserva. La que manda es public.booking_window() / book_time_block() en la base
// (migración 2026-12-10_01_last_minute_bookings.sql); esta copia sirve para pintar la UI y dar
// feedback rápido. Si cambias un número acá, cámbialo también allá.
export const REGULAR_MIN_HOURS = 12
export const LAST_MINUTE_MIN_HOURS = 2
export const CANCEL_CUTOFF_HOURS = 4

export type BookingWindow =
  | 'regular'      // faltan 12 h o más y hay cupo
  | 'last_minute'  // entre 2 y 12 h, con entre 1 y capacidad − 1 reservas confirmadas
  | 'started'
  | 'too_soon'     // faltan menos de 2 h
  | 'empty'        // menos de 12 h y nadie inscrito
  | 'full'

type BlockLike = Pick<TimeBlock, 'start_time' | 'current_count' | 'max_capacity'>

export function getBookingWindow(block: BlockLike, now: Date): BookingWindow {
  const hours = (new Date(block.start_time).getTime() - now.getTime()) / 3_600_000
  if (hours <= 0) return 'started'
  if (block.current_count >= block.max_capacity) return 'full'
  if (hours >= REGULAR_MIN_HOURS) return 'regular'
  if (hours < LAST_MINUTE_MIN_HOURS) return 'too_soon'
  if (block.current_count < 1) return 'empty'
  return 'last_minute'
}

export function isBookable(w: BookingWindow) {
  return w === 'regular' || w === 'last_minute'
}

export const BOOKING_WINDOW_ERRORS: Record<Exclude<BookingWindow, 'regular' | 'last_minute'>, string> = {
  started: 'La clase ya comenzó',
  too_soon: 'Las reservas cierran 2 horas antes de la clase',
  empty: 'Con menos de 12 horas de anticipación solo puedes reservar en bloques que ya tienen alumnos inscritos',
  full: 'Este bloque ya no tiene cupos disponibles',
}

export const LAST_MINUTE_LABEL = 'Cupo de último minuto 🔥'
export const LAST_MINUTE_NOTICE =
  'Esta es una reserva de último minuto. Si cancelas con menos de 4 horas de anticipación, se descontará la clase.'

export function spotsLabel(n: number) {
  return `${n} ${n === 1 ? 'cupo' : 'cupos'}`
}
