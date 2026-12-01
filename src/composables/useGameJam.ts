import { computed, ref } from 'vue'
import { supabase } from '../lib/supabase'

const opensAt = ref(Date.parse('2026-12-05T00:00:00+08:00'))
const closesAt = ref(Date.parse('2026-12-13T20:00:00+08:00'))
const now = ref(Date.now())

export const registrationOpen = computed(() => now.value >= opensAt.value && now.value < closesAt.value)
export const registrationStatus = computed(() =>
  now.value < opensAt.value ? '12 月 5 日开放报名与组队' : '报名与组队已结束'
)

export function refreshGameJamWindow() {
  now.value = Date.now()
  void supabase.rpc('get_game_jam_window').single().then(({ data }) => {
    const schedule = data as { opens_at: string; closes_at: string } | null
    if (schedule) {
      opensAt.value = Date.parse(schedule.opens_at)
      closesAt.value = Date.parse(schedule.closes_at)
    }
  })
}
