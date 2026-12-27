import type { Gift } from './gifts'
import { requireSupabase } from './supabase'

export const miniGames = {
  santa_says: 'Santa Says',
  christmas_quiz: 'Christmas Quiz',
  gift_catch: 'Gift Catch',
  mystery_number: 'Mystery Number',
  christmas_memory: 'Christmas Memory',
  pass_the_bomb: 'Pass the Bomb',
} as const

export type GameKey = keyof typeof miniGames

export type CatalogGame = {
  key: GameKey
  enabled: boolean
  used: boolean
}

export const gameInstructions: Record<GameKey, string> = {
  santa_says: 'Olhe para a TV. Se a frase começar com “Santa says”, toque no símbolo indicado antes que o tempo termine. Se não começar, não toque. Quem errar ou perder um comando válido sai do minigame.',
  christmas_quiz: 'Responda oito perguntas pelo celular. Vence quem acertar mais; em caso de empate, vence quem tiver o menor tempo total nas respostas corretas.',
  gift_catch: 'Toque nos presentes enquanto caem para acumular pontos.\n\nCuidado: tocar no carvão encerra sua coleta. Vence quem somar mais pontos quando restar um jogador.',
  mystery_number: 'Envie um palpite de 1 a 100 no celular. Quem chegar mais perto do número secreto vence. Em caso de empate, a resposta mais rápida ganha.',
  christmas_memory: 'Memorize os símbolos na TV, espere desaparecerem e toque nos mesmos símbolos na mesma ordem no celular. A sequência fica maior a cada nível. Errar a ordem elimina você.',
  pass_the_bomb: 'Quando você receber a bomba, toque no nome de outro jogador para passá-la. O tempo é secreto e não reinicia a cada troca. Quem estiver com ela quando explodir sai. O último sobrevivente vence!',
}

export const memorySymbols = {
  tree: { emoji: '🎄', label: 'Árvore' },
  gift: { emoji: '🎁', label: 'Presente' },
  bell: { emoji: '🔔', label: 'Sino' },
  star: { emoji: '⭐', label: 'Estrela' },
} as const

export type MemorySymbol = keyof typeof memorySymbols

export const santaSymbols = {
  ...memorySymbols,
  snowman: { emoji: '⛄', label: 'Boneco de neve' },
  candy: { emoji: '🍬', label: 'Doce' },
} as const

export type SantaSymbol = keyof typeof santaSymbols

export type MysteryNumberResult = {
  secret_number: number
  winner_guess: number | null
  entries: { player_id: string; guess: number; distance: number }[]
}

export type MemoryResult = {
  final_level: number
  sequence: MemorySymbol[]
  winner_level: number | null
  winner_correct_positions: number | null
  entries: { player_id: string; correct_positions: number }[]
}

export type GiftCatchItem = {
  number: number
  lane: number
  kind: 'normal' | 'gold' | 'coal'
  spawn_ms: number
  fall_ms: number
}

export type GiftCatchHit = { number: number; points: number }

export type GiftCatchScore = {
  player_id: string
  score: number
  hits: number
  positive_hits: number
  eliminated?: boolean
}

export type GiftCatchState = {
  survival?: boolean
  active_count?: number
  own_eliminated?: boolean
  items: GiftCatchItem[]
  scores: GiftCatchScore[]
  own_hits: GiftCatchHit[]
}

export type GiftCatchResult = {
  survival?: boolean
  winner_score: number | null
  scores: GiftCatchScore[]
}

export type BombState = {
  holder_player_id: string
  turn_number: number
  ready_at: string
  active_player_ids: string[]
  last_eliminated_player_id: string | null
}

export type BombResult = {
  bomb_eliminations: string[]
}

export type SantaState = {
  number: number
  symbol: SantaSymbol | null
  obey: boolean | null
  starts_at: string
  ends_at: string
  active_count: number
  own_active: boolean
  own_answer: SantaSymbol | null
}

export type SantaResult = {
  santa_commands: number
}

export const quizCategoryLabels: Record<string, string> = {
  natal: 'Natal',
  pop: 'Pop Culture',
  australia: 'Austrália',
  brasil: 'Brasil',
}

export type QuizState = {
  number: number
  total: number
  question: string
  artwork?: 'abaporu' | null
  category?: string
  eligible?: boolean
  options: string[]
  starts_at: string
  answer_ends_at: string
  reveal_ends_at: string | null
  correct_option: number | null
  submitted_count: number
  own_answer: number | null
  own_score: number
  answers?: { player_id: string; option: number }[]
}

export type QuizResult = {
  quiz_questions: number
  quiz_winner_score: number | null
  quiz_scores: { player_id: string; score: number; correct_seconds?: number }[]
  quiz_report?: QuizReport
}

export type GameResult = MysteryNumberResult | MemoryResult | GiftCatchResult | BombResult | SantaResult | QuizResult

export type MemoryState = {
  level: number
  sequence_length: number
  study_starts_at: string
  study_ends_at: string
  answer_ends_at: string
  sequence: MemorySymbol[] | null
  is_active: boolean
  eliminated_level: number | null
  own_answer: MemorySymbol[] | null
}

export type GameRound = {
  id: string
  room_id: string
  round_number: number
  phase?: 1 | 2
  game_key: GameKey
  status: 'roulette' | 'playing' | 'completed'
  quiz_review_status?: 'ready' | 'visible' | 'dismissed' | null
  reveal_at: string
  roulette_attempts?: GameKey[]
  starts_at: string | null
  ends_at: string | null
  winner_player_id: string | null
  result: GameResult | null
  completed_at: string | null
}

export type QuizReport = { number: number; question: string; correct_answer?: string; answers: { player_id: string; correct: boolean; seconds: number }[] | null }[]

export type GameState = {
  round: GameRound | null
  catalog: CatalogGame[]
  wins: Record<string, number>
  bonus_wins?: Record<string, number>
  history?: { game_key: GameKey; phase: number; winner_player_id: string | null; completed_at?: string; round_number?: number; result?: GameResult | null; gift_snapshot?: Gift[] | null; performances?: { player_id: string; detail: string }[]; quiz_report?: QuizReport | null }[]
  submitted_count: number
  participant_count: number
  own_guess: number | null
  memory: MemoryState | null
  gift_catch?: GiftCatchState | null
  bomb?: BombState | null
  santa?: SantaState | null
  quiz?: QuizState | null
  server_now: string
  clockOffset: number
}

export async function getGameState(roomId: string): Promise<GameState> {
  const requestedAt = Date.now()
  const { data, error } = await requireSupabase().rpc('get_game_state', { p_room_id: roomId })
  if (error) throw error
  if (!data) throw new Error('Informações do minigame indisponíveis.')
  const state = data as Omit<GameState, 'clockOffset'>
  return { ...state, clockOffset: Date.parse(state.server_now) - (requestedAt + Date.now()) / 2 }
}

export async function spinRoulette(code: string, requestId: string) {
  const { error } = await requireSupabase().rpc('spin_game_roulette', { p_code: code, p_request_id: requestId })
  if (error) throw error
}

export async function startSantaPractice(code: string, roundId: string) {
  const { error } = await requireSupabase().rpc('start_santa_practice', { p_code: code, p_round_id: roundId })
  if (error) throw error
}

export async function setQuizReview(code: string, roundId: string, status: 'visible' | 'dismissed') {
  const { error } = await requireSupabase().rpc('set_quiz_review', { p_code: code, p_round_id: roundId, p_status: status })
  if (error) throw error
}

export async function finishGiftCatchEmergency(code: string, roundId: string) {
  const { error } = await requireSupabase().rpc('finish_gift_catch_emergency', { p_code: code, p_round_id: roundId })
  if (error) throw error
}

export async function startGameRound(code: string, roundId: string) {
  const { error } = await requireSupabase().rpc('start_game_round', { p_code: code, p_round_id: roundId })
  if (error) throw error
}

export async function submitMysteryNumber(roundId: string, guess: number) {
  const { error } = await requireSupabase().rpc('submit_mystery_number', { p_round_id: roundId, p_guess: guess })
  if (error) throw error
}

export async function submitMemorySequence(roundId: string, level: number, answer: MemorySymbol[]) {
  const { error } = await requireSupabase().rpc('submit_memory_sequence', {
    p_round_id: roundId, p_level: level, p_answer: answer,
  })
  if (error) throw error
}

export async function catchGiftItem(roundId: string, itemNumber: number): Promise<GiftCatchHit> {
  const { data, error } = await requireSupabase().rpc('catch_gift_item', {
    p_round_id: roundId, p_item_number: itemNumber,
  })
  if (error) throw error
  return { number: data.item_number, points: data.points }
}

export async function advanceGiftCatch(roundId: string) {
  const { error } = await requireSupabase().rpc('advance_gift_catch', { p_round_id: roundId })
  if (error) throw error
}

export async function passBomb(roundId: string, targetPlayerId: string, turnNumber: number) {
  const { error } = await requireSupabase().rpc('pass_bomb', {
    p_round_id: roundId, p_target_player_id: targetPlayerId, p_turn_number: turnNumber,
  })
  if (error) throw error
}

export async function submitSantaAnswer(roundId: string, commandNumber: number, symbol: SantaSymbol): Promise<boolean> {
  const { data, error } = await requireSupabase().rpc('submit_santa_answer', {
    p_round_id: roundId, p_command_number: commandNumber, p_symbol: symbol,
  })
  if (error) throw error
  return Boolean(data)
}

export async function submitQuizAnswer(roundId: string, questionNumber: number, option: number): Promise<boolean> {
  const { data, error } = await requireSupabase().rpc('submit_quiz_answer', {
    p_round_id: roundId, p_question_number: questionNumber, p_option: option,
  })
  if (error) throw error
  return Boolean(data)
}

export async function finishGameRound(roundId: string) {
  const { error } = await requireSupabase().rpc('finish_game_round', { p_round_id: roundId })
  if (error) throw error
}

export function secondsUntil(timestamp: string | null, now: number) {
  return timestamp ? Math.max(0, Math.ceil((Date.parse(timestamp) - now) / 1000)) : 0
}


export type RouletteFrame = {
  game: GameKey
  previousGame: GameKey | null
  index: number
  elapsed: number
  phase: 'spinning' | 'rejected' | 'landed' | 'selected'
}

const rouletteAttemptDuration = 4000
export const rouletteSpinDuration = 2900

export function getRouletteFrame(round: GameRound, now: number): RouletteFrame {
  const attempts = round.roulette_attempts?.length ? round.roulette_attempts : [round.game_key]
  const revealAt = Date.parse(round.reveal_at)
  const totalElapsed = Math.max(0, now - (revealAt - attempts.length * rouletteAttemptDuration))
  const index = Math.min(attempts.length - 1, Math.floor(totalElapsed / rouletteAttemptDuration))
  const elapsed = Math.min(rouletteAttemptDuration, totalElapsed - index * rouletteAttemptDuration)

  let phase: RouletteFrame['phase'] = 'spinning'
  if (now >= revealAt) {
    phase = 'selected'
  } else if (elapsed >= rouletteSpinDuration) {
    phase = index < attempts.length - 1 ? 'rejected' : 'landed'
  }

  return { game: attempts[index], previousGame: attempts[index - 1] ?? null, index, elapsed, phase }
}
