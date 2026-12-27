import type { PlayerCharacterId } from '../data/characters'
import { getUserId, requireSupabase } from './supabase'

export const stages = ['attention', 'warning', 'lounge'] as const

export type Stage = (typeof stages)[number]

export type Room = {
  id: string
  code: string
  name: string
  host_id: string
  player_limit: number
  gift_count: number
  round_count: number
  stage: Stage
  demo_mode?: boolean
  host_photo?: string | null
  finale_status?: 'bonus' | 'completed' | null
}

export type Player = {
  id: string
  room_id: string
  user_id: string | null
  is_bot?: boolean
  illustrated_avatar?: boolean
  name: string
  character_id: PlayerCharacterId
  victory_phrase: string
  photo: string
}

export type RoomInfo = Pick<Room, 'id' | 'code' | 'name' | 'player_limit' | 'stage'> & {
  player_count: number
  is_host: boolean
}

export type RoomSettings = {
  name: string
  playerLimit: number
  giftCount: number
  roundCount: number
  returnNames?: string[]
  hostPhoto?: string
}

export type PlayerProfile = {
  name: string
  characterId: PlayerCharacterId
  victoryPhrase: string
  photo: string
}

export async function createRoom(settings: RoomSettings): Promise<Room> {
  await getUserId()
  const { data, error } = await requireSupabase().rpc('create_configured_room', {
    p_name: settings.name,
    p_player_limit: settings.playerLimit,
    p_gift_count: settings.giftCount,
    p_return_names: settings.returnNames ?? [],
    p_host_photo: settings.hostPhoto ?? '', 
  })
  if (error) throw error
  return data as Room
}

export async function getRoomInfo(code: string): Promise<RoomInfo> {
  await getUserId()
  const { data, error } = await requireSupabase().rpc('get_room_info', { p_code: code }).maybeSingle()
  if (error) throw error
  if (!data) throw new Error('Sala não encontrada. Confira o QR Code.')
  return data as RoomInfo
}

export async function getRoom(code: string): Promise<Room> {
  const { data, error } = await requireSupabase()
    .from('rooms').select('*').eq('code', code.toUpperCase()).maybeSingle()
  if (error) throw error
  if (!data) throw new Error('Você não tem acesso a esta sala.')
  return data as Room
}

export async function getPlayers(roomId: string): Promise<Player[]> {
  const { data, error } = await requireSupabase()
    .from('players').select('*').eq('room_id', roomId).order('joined_at')
  if (error) throw error
  return data as Player[]
}

export async function getOwnPlayer(roomId: string): Promise<Player | null> {
  const userId = await getUserId()
  const { data, error } = await requireSupabase()
    .from('players').select('*').eq('room_id', roomId).eq('user_id', userId).maybeSingle()
  if (error) throw error
  return data as Player | null
}

export async function joinRoom(code: string, profile: PlayerProfile): Promise<Player> {
  await getUserId()
  const { data, error } = await requireSupabase().rpc('join_room', {
    p_code: code,
    p_name: profile.name,
    p_character_id: profile.characterId,
    p_victory_phrase: profile.victoryPhrase,
    p_photo: profile.photo,
  })
  if (error) throw error
  return data as Player
}

export async function setRoomStage(code: string, stage: Stage): Promise<Room> {
  const { data, error } = await requireSupabase().rpc('set_room_stage', {
    p_code: code,
    p_stage: stage,
  })
  if (error) throw error
  return data as Room
}

export async function setHostPhoto(code: string, photo: string): Promise<Room> {
  const { data, error } = await requireSupabase().rpc('set_host_photo', { p_code: code, p_photo: photo })
  if (error) throw error
  return data as Room
}

export async function resetRoomGame(code: string): Promise<Room> {
  const { data, error } = await requireSupabase().rpc('reset_room_game', { p_code: code })
  if (error) throw error
  return data as Room
}

export async function resetRoomCompletely(code: string): Promise<Room> {
  const { data, error } = await requireSupabase().rpc('reset_room_completely', { p_code: code })
  if (error) throw error
  return data as Room
}

export async function issuePlayerRecovery(code: string, playerId: string): Promise<string> {
  const { data, error } = await requireSupabase().rpc('issue_player_recovery', {
    p_code: code, p_player_id: playerId,
  })
  if (error) throw error
  return data as string
}

export async function recoverPlayer(token: string): Promise<string> {
  await getUserId()
  const { data, error } = await requireSupabase().rpc('recover_player', { p_token: token })
  if (error) throw error
  return data as string
}

export async function getLatestHostRoom(): Promise<Room | null> {
  const userId = await getUserId()
  const { data, error } = await requireSupabase()
    .from('rooms').select('*').eq('host_id', userId).eq('demo_mode', false)
    .order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (error) throw error
  return data as Room | null
}
