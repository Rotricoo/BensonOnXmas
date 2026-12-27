import type { Room } from './rooms'
import { getUserId, requireSupabase } from './supabase'

export async function createDemoRoom(botCount: number): Promise<Room> {
  await getUserId()
  const { data, error } = await requireSupabase().rpc('create_demo_room', { p_bot_count: botCount })
  if (error) throw error
  return data as Room
}

export async function spinDemoRoulette(code: string) {
  const { error } = await requireSupabase().rpc('spin_demo_roulette', { p_code: code })
  if (error) throw error
}
