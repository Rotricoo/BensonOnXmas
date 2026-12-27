import { useCallback, useEffect, useRef, useState } from 'react'
import { getPlayers, getRoom } from '../lib/rooms'
import type { GameState } from '../lib/games'
import type { GiftState } from '../lib/gifts'
import type { Player, Room } from '../lib/rooms'
import { errorMessage, getUserId, requireSupabase } from '../lib/supabase'

type RoomView = 'dashboard' | 'tv' | 'player'

export type RoomState = {
  room: Room
  players: Player[]
  giftState: GiftState
  gameState: GameState
  isHost: boolean
  latencyMs: number
}

type RoomSnapshot = {
  room: Room
  gift_state: GiftState | null
  game_state: Omit<GameState, 'clockOffset'>
  history_version: string
}

function isSpectating(state: RoomState, userId: string, view: RoomView) {
  if (view !== 'player' || state.room.finale_status !== 'bonus') return false
  const player = state.players.find((entry) => entry.user_id === userId)
  return !state.giftState.bonus_finalists?.some((entry) => entry.player_id === player?.id)
}

function pollDelay(state: RoomState | undefined, userId: string, view: RoomView) {
  if (!state) return 1500
  if (state.room.finale_status === 'completed') return 15000
  if (state.room.demo_mode) return 900
  if (isSpectating(state, userId, view)) return 4500
  if (state.gameState.round?.status === 'playing') {
    return view === 'dashboard' ? 700 : view === 'tv' ? 900 : 1300
  }
  return 3000
}

function needsTick(state: RoomState, userId: string, view: RoomView, lastTick: number) {
  const { gameState } = state
  const round = gameState.round
  if (state.room.demo_mode) {
    const mission = state.giftState.latest_reward
    const botChoosing = mission?.status === 'pending' &&
      state.players.some((player) => player.id === mission.winner_player_id && player.is_bot)
    return (round?.status === 'playing' || botChoosing) && Date.now() - lastTick >= 900
  }
  if (round?.status !== 'playing' || isSpectating(state, userId, view)) return false
  const localNow = Date.now()
  const now = localNow + gameState.clockOffset
  if (round.game_key === 'pass_the_bomb') {
    // The fuse is secret. The server checks whether it has expired without locking
    // the room before the deadline. Other views are slower fallbacks.
    return localNow - lastTick >= (view === 'dashboard' ? 700 : view === 'tv' ? 2200 : 3800)
  }
  if (round.game_key === 'gift_catch' && gameState.gift_catch?.survival && round.starts_at) {
    const lastItem = gameState.gift_catch.items.at(-1)
    const elapsed = now - Date.parse(round.starts_at)
    const horizon = lastItem ? lastItem.spawn_ms + lastItem.fall_ms - elapsed : 0
    return horizon < (view === 'dashboard' ? 8000 : view === 'tv' ? 6000 : 4000) &&
      localNow - lastTick >= 1000
  }
  const grace = view === 'dashboard' ? 100 : view === 'tv' ? 900 : 2200
  return Boolean(round.ends_at && now >= Date.parse(round.ends_at) + grace) &&
    localNow - lastTick >= 1200
}

export function useRoom(code: string | null, view: RoomView = 'player') {
  const [state, setState] = useState<RoomState>()
  const [error, setError] = useState('')
  const [connection, setConnection] = useState<'connecting' | 'connected' | 'offline'>('connecting')
  const revision = useRef(0)
  const refreshRef = useRef<(() => Promise<void>) | null>(null)
  const refreshRoom = useCallback(async () => { await refreshRef.current?.() }, [])

  const updateRoom = useCallback((room: Room) => {
    revision.current += 1
    setState((current) => current?.room.id === room.id ? { ...current, room } : current)
    void refreshRef.current?.()
  }, [])

  useEffect(() => {
    if (!code) return
    const roomCode = code
    let active = true
    let unsubscribe: (() => void) | undefined
    let retryTimer: number | undefined

    async function connect() {
      try {
        const userId = await getUserId()
        const initialRoom = await getRoom(roomCode)
        const client = requireSupabase()
        await client.realtime.setAuth()
        if (!active) return

        let current: RoomState | undefined
        let roster: Player[] = []
        let rosterDirty = true
        let rosterFetchedAt = 0
        let historyVersion = ''
        let history: GameState['history'] = []
        let lastTick = 0
        let pollTimer: number | undefined
        let eventTimer: number | undefined
        let lastStarted = 0
        let pending: Promise<void> | null = null
        let queued = false

        function schedulePoll() {
          window.clearTimeout(pollTimer)
          if (active) pollTimer = window.setTimeout(() => void refresh(false, false), pollDelay(current, userId, view))
        }

        function scheduleEvent(includePlayers = false) {
          if (includePlayers) rosterDirty = true
          if (!active || eventTimer !== undefined) return
          const spacing = current && isSpectating(current, userId, view) ? 1800 : 320
          eventTimer = window.setTimeout(() => {
            eventTimer = undefined
            void refresh()
          }, Math.max(120, spacing - (Date.now() - lastStarted)))
        }

        function refresh(includePlayers = false, important = true): Promise<void> {
          if (includePlayers) rosterDirty = true
          if (!active) return Promise.resolve()
          if (pending) {
            if (important) queued = true
            return pending
          }
          window.clearTimeout(pollTimer)
          lastStarted = Date.now()
          const currentRevision = revision.current

          pending = (async () => {
            try {
              const round = current?.gameState.round
              if (current && round && needsTick(current, userId, view, lastTick)) {
                lastTick = Date.now()
                const { error: tickError } = current.room.demo_mode
                  ? await client.rpc('tick_demo_room', { p_room_id: initialRoom.id })
                  : await client.rpc('tick_room_game', { p_round_id: round.id })
                // Read the snapshot even when an automatic progression request failed.
                if (tickError && active) setError(errorMessage(tickError))
              }

              const requestedAt = Date.now()
              const { data, error: snapshotError } = await client.rpc('get_room_snapshot', {
                p_room_id: initialRoom.id,
                p_gift_revision: current?.giftState.revision ?? -1,
                p_history_version: view === 'dashboard' ? historyVersion : null,
              })
              const receivedAt = Date.now()
              if (snapshotError) throw snapshotError
              if (!data) throw new Error('Você não tem acesso a esta sala.')
              const snapshot = data as RoomSnapshot
              const giftState = snapshot.gift_state ?? current?.giftState
              if (!giftState) throw new Error('Informações dos presentes indisponíveis.')

              const measuredOffset = Date.parse(snapshot.game_state.server_now) - (requestedAt + receivedAt) / 2
              const previousOffset = current?.gameState.clockOffset
              // A congested request is a poor clock sample. Keep the last good
              // estimate rather than jumping the countdown mid-question.
              const clockOffset = previousOffset === undefined || receivedAt - requestedAt < 700
                ? measuredOffset : previousOffset

              if (snapshot.game_state.history) {
                history = snapshot.game_state.history
                historyVersion = snapshot.history_version
              }

              const drawnAt = giftState.drawn_at
              if (rosterDirty || !current || drawnAt !== current.giftState.drawn_at ||
                Date.now() - rosterFetchedAt >= 60000) {
                rosterDirty = false
                try {
                  roster = await getPlayers(initialRoom.id)
                  rosterFetchedAt = Date.now()
                } catch (cause) {
                  rosterDirty = true
                  // Preserve the cached participants during a transient failure.
                  if (!current) throw cause
                }
              }

              current = {
                room: { ...snapshot.room, host_photo: initialRoom.host_photo },
                players: roster,
                giftState,
                gameState: { ...snapshot.game_state, history, clockOffset },
                isHost: initialRoom.host_id === userId,
                latencyMs: receivedAt - requestedAt,
              }

              if (active && currentRevision === revision.current) {
                setState(current)
                setError('')
                setConnection('connected')
              }
            } catch (cause) {
              if (active) {
                setError(errorMessage(cause))
                setConnection('offline')
              }
            }
          })().finally(() => {
            pending = null
            if (queued) {
              queued = false
              scheduleEvent()
            } else {
              schedulePoll()
            }
          })
          return pending
        }

        refreshRef.current = refresh
        const refreshRoster = () => scheduleEvent(true)
        const refreshState = () => scheduleEvent()
        const refreshVisible = () => {
          if (document.visibilityState === 'visible') void refresh()
        }
        const reportOffline = () => { if (active) setConnection('offline') }

        const channel = client.channel(`room:${initialRoom.id}`)
          .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'rooms', filter: `id=eq.${initialRoom.id}` }, refreshState)
          .on('postgres_changes', { event: '*', schema: 'public', table: 'players', filter: `room_id=eq.${initialRoom.id}` }, refreshRoster)
          .subscribe((status) => {
            if (!active) return
            if (status === 'SUBSCRIBED') refreshRoster()
            else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') reportOffline()
          })

        window.addEventListener('online', refreshRoster)
        window.addEventListener('offline', reportOffline)
        document.addEventListener('visibilitychange', refreshVisible)
        unsubscribe = () => {
          if (refreshRef.current === refresh) refreshRef.current = null
          window.clearTimeout(pollTimer)
          window.clearTimeout(eventTimer)
          window.removeEventListener('online', refreshRoster)
          window.removeEventListener('offline', reportOffline)
          document.removeEventListener('visibilitychange', refreshVisible)
          void client.removeChannel(channel)
        }
        await refresh()
      } catch (cause) {
        if (active) {
          setError(errorMessage(cause))
          setConnection('offline')
          if (errorMessage(cause) !== 'Você não tem acesso a esta sala.') {
            retryTimer = window.setTimeout(() => void connect(), 3000)
          }
        }
      }
    }

    void connect()
    return () => {
      active = false
      window.clearTimeout(retryTimer)
      unsubscribe?.()
    }
  }, [code, view])

  return { state, error, connection, updateRoom, refreshRoom }
}
