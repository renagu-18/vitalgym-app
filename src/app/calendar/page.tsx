import { redirect } from 'next/navigation'
import { createClient } from '@/lib/supabase/server'
import MonthCalendar from '@/components/calendar/MonthCalendar'

export default async function CalendarPage({
  searchParams,
}: {
  searchParams: Promise<{ month?: string; day?: string; block?: string }>
}) {
  const params = await searchParams

  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) redirect('/login')

  const nowSantiago = new Date(
    new Date().toLocaleString('en-US', { timeZone: 'America/Santiago' })
  )
  const todayKey = nowSantiago.toLocaleDateString('en-CA', { timeZone: 'America/Santiago' })

  let year = nowSantiago.getFullYear()
  let month = nowSantiago.getMonth()

  // ?day=YYYY-MM-DD (desde el banner del dashboard) también fija el mes.
  const initialDay = params.day && /^\d{4}-\d{2}-\d{2}$/.test(params.day) ? params.day : null
  const monthParam = params.month ?? initialDay?.slice(0, 7)

  if (monthParam && /^\d{4}-\d{2}$/.test(monthParam)) {
    const [y, m] = monthParam.split('-').map(Number)
    if (y >= 2025 && y <= 2028 && m >= 1 && m <= 12) {
      year = y
      month = m - 1
    }
  }

  const monthStart = new Date(year, month, 1)
  const monthEnd = new Date(year, month + 1, 0, 23, 59, 59)

  const [{ data: timeBlocks }, { data: sub }] = await Promise.all([
    supabase
      .from('time_blocks')
      .select('*')
      .eq('is_active', true)
      .gte('start_time', monthStart.toISOString())
      .lte('start_time', monthEnd.toISOString())
      .order('start_time'),
    // Saldo derivado (plan + ajustes - usadas) de la suscripción vigente hoy.
    supabase
      .from('subscription_class_balance')
      .select('available')
      .eq('client_id', user.id)
      .eq('is_current', true)
      .order('start_date', { ascending: false })
      .limit(1)
      .maybeSingle(),
  ])

  const blockIds = (timeBlocks ?? []).map(b => b.id)

  const { data: myBookings } = blockIds.length
    ? await supabase
        .from('bookings')
        .select('id, time_block_id, status')
        .eq('client_id', user.id)
        .in('time_block_id', blockIds)
        .neq('status', 'cancelled')
    : { data: [] }

  const monthStr = `${year}-${String(month + 1).padStart(2, '0')}`

  return (
    <MonthCalendar
      timeBlocks={timeBlocks ?? []}
      myBookings={myBookings ?? []}
      month={monthStr}
      todayKey={todayKey}
      serverNow={new Date().toISOString()}
      classesRemaining={sub?.available ?? 0}
      initialDay={initialDay}
      initialBlockId={params.block ?? null}
    />
  )
}
