import { requireSupabase } from './supabase'

export const rewards = {
  secret: { title: 'Missão secreta', description: 'O vencedor recebeu uma missão privada.' },
  gift_swap: {
    title: 'Gift Swap',
    description: 'Escolha outro jogador. Você recebe o Gift dele e ele recebe o seu.',
  },
  santas_peek: {
    title: "Santa's Peek",
    description: "Escolha o Gift de outro jogador para ver o que tem dentro, em segredo. Ninguém troca de presente.",
  },
  steal_reveal: {
    title: 'Steal & Reveal',
    description: 'Escolha um Gift de outro jogador. Depois de espiar o presente físico com o host, decida se quer trocar os dois Gifts.',
  },
  double_trouble: {
    title: 'Double Trouble',
    description: 'Escolha dois outros jogadores. Eles trocam de Gift entre si; você mantém o seu.',
  },
  christmas_shield: {
    title: 'Christmas Shield',
    description: 'Ative o escudo para proteger seu Gift contra uma troca feita por outro jogador.',
  },
  christmas_chaos: {
    title: 'Christmas Chaos',
    description: 'Ao confirmar, o jogo troca aleatoriamente os Gifts dos outros jogadores. Você mantém o seu e os Shields protegem seus donos.',
  },
} as const

export type RewardType = keyof typeof rewards

export type Gift = {
  id: string
  room_id: string
  number: number
  owner_player_id: string | null
  shielded: boolean
}

export type GiftReward = {
  id: string
  room_id: string
  winner_player_id: string
  reward_type: RewardType
  status: 'pending' | 'revealed' | 'completed' | 'skipped'
  target_player_id: string | null
  second_target_player_id: string | null
  target_gift_number: number | null
  result: string | null
  gift_snapshot?: Gift[] | null
  created_at?: string
  resolved_at?: string | null
}

export type GiftState = {
  gifts: Gift[]
  latest_reward: GiftReward | null
  drawn_at: string | null
  revision: number
  return_player_ids?: string[] | null
  return_names?: string[] | null
  mission_history?: GiftReward[] | null
  bonus_finalists?: { player_id: string; final_rank: number | null }[]
  bonus_choice?: { player_id: string; available: number[] } | null
  bonus_gifts?: { number: number; owner_player_id: string }[]
}

export type RewardAction = 'select' | 'accept' | 'swap' | 'keep' | 'finish' | 'cancel'

export function isActiveReward(reward: GiftReward | null): reward is GiftReward & { status: 'pending' | 'revealed' } {
  return reward?.status === 'pending' || reward?.status === 'revealed'
}

export async function getGiftState(roomId: string): Promise<GiftState> {
  const { data, error } = await requireSupabase().rpc('get_gift_state', { p_room_id: roomId })
  if (error) throw error
  if (!data) throw new Error('Informações dos presentes indisponíveis.')
  return data as GiftState
}

export async function drawGifts(code: string) {
  const { error } = await requireSupabase().rpc('draw_room_gifts', { p_code: code })
  if (error) throw error
}

export async function setGiftReturn(code: string, playerId: string, returnsGift: boolean) {
  const { error } = await requireSupabase().rpc('set_gift_return', {
    p_code: code, p_player_id: playerId, p_returns: returnsGift,
  })
  if (error) throw error
}

export async function startFinale(code: string) {
  const { error } = await requireSupabase().rpc('start_finale', { p_code: code })
  if (error) throw error
}

export async function drawBonusGiftEmergency(code: string, playerId: string, availableCount: number) {
  const { error } = await requireSupabase().rpc('draw_bonus_gift_emergency', {
    p_code: code, p_player_id: playerId, p_available_count: availableCount,
  })
  if (error) throw error
}

export async function chooseBonusGift(code: string, number: number) {
  const { error } = await requireSupabase().rpc('choose_bonus_gift', { p_code: code, p_number: number })
  if (error) throw error
}

export async function finishFinale(code: string) {
  const { error } = await requireSupabase().rpc('finish_finale', { p_code: code })
  if (error) throw error
}

export async function resolveReward(
  code: string, rewardId: string, action: RewardAction, targetId?: string, secondTargetId?: string,
) {
  const { error } = await requireSupabase().rpc('resolve_gift_reward', {
    p_code: code,
    p_reward_id: rewardId,
    p_action: action,
    p_target_player_id: targetId ?? null,
    p_second_target_player_id: secondTargetId ?? null,
  })
  if (error) throw error
}
