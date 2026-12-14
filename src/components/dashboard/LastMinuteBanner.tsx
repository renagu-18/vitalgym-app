import Link from 'next/link'
import { Flame } from 'lucide-react'
import type { TimeBlock } from '@/types/database'
import { LAST_MINUTE_LABEL } from '@/lib/booking-rules'

type Block = Pick<TimeBlock, 'id' | 'start_time' | 'current_count' | 'max_capacity'>

const fmtTime = (iso: string) =>
  new Date(iso).toLocaleTimeString('es-CL', {
    hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'America/Santiago',
  })

// Se muestra solo si el cliente no tiene reserva hoy, tiene clases disponibles y hay bloques de
// hoy que entran por la regla de último minuto (lo decide dashboard/page.tsx). `blocks` viene
// ordenado por hora; el botón reserva el más próximo.
export default function LastMinuteBanner({ blocks, todayKey }: { blocks: Block[]; todayKey: string }) {
  const first = blocks[0]
  if (!first) return null

  const slots = new Intl.ListFormat('es', { style: 'long', type: 'conjunction' }).format(
    blocks.map(b => `${fmtTime(b.start_time)} (${b.max_capacity - b.current_count})`),
  )

  return (
    <div className="bg-orange-50 border border-orange-200 rounded-2xl p-4">
      <div className="flex items-start gap-3">
        <div className="w-10 h-10 rounded-xl bg-orange-100 flex items-center justify-center shrink-0">
          <Flame size={20} className="text-orange-500" />
        </div>
        <div className="flex-1 min-w-0">
          <p className="text-[10px] font-bold text-orange-600 uppercase tracking-widest">{LAST_MINUTE_LABEL}</p>
          <p className="text-sm font-bold text-gray-900 mt-1">¿Se te olvidó agendar?</p>
          <p className="text-sm text-gray-700 mt-0.5">Hoy quedan cupos a las {slots}.</p>
        </div>
      </div>
      <Link
        href={`/calendar?day=${todayKey}&block=${first.id}`}
        className="mt-4 w-full flex items-center justify-center bg-orange-500 hover:bg-orange-600 text-white
                   text-sm font-semibold py-2.5 rounded-xl transition-colors"
      >
        Reservar a las {fmtTime(first.start_time)}
      </Link>
    </div>
  )
}
