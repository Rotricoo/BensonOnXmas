import { useRef, useState } from 'react'
import type { CSSProperties } from 'react'
import { catchGiftItem, secondsUntil } from '../../../lib/games'
import type { GameState, GiftCatchHit, GiftCatchItem } from '../../../lib/games'
import { errorMessage } from '../../../lib/supabase'

const itemLabels = {
  normal: { symbol: '🎁', points: '+1', label: 'Presente, um ponto' },
  gold: { symbol: '🎁', points: '+3', label: 'Presente dourado, três pontos' },
  coal: { symbol: '🪨', points: '−2', label: 'Carvão, menos dois pontos' },
} as const

type FallingGiftProps = {
  item: GiftCatchItem
  elapsed: number
  onCatch: () => void
  survival: boolean
}

function FallingGift({ item, elapsed, onCatch, survival }: FallingGiftProps) {
  const [animationOffset] = useState(() => Math.max(0, elapsed - item.spawn_ms))
  const { symbol, points, label } = itemLabels[item.kind]
  const size = item.kind === 'coal' ? 1 : [0.78, 1.15, 0.94, 1.08, 0.86][item.number % 5]

  return (
    <button
      type="button"
      className={`gift-catch__item gift-catch__item--${item.kind}`}
      style={{
        '--gift-lane': `${item.lane * 25 + 12.5}%`,
        '--gift-duration': `${item.fall_ms}ms`,
        '--gift-size': size,
        '--gift-delay': `-${animationOffset}ms`,
      } as CSSProperties}
      aria-label={survival && item.kind === 'coal' ? 'Carvão, elimina você' : label}
      onPointerDown={(event) => {
        if (event.pointerType === 'mouse' && event.button !== 0) return
        event.preventDefault()
        onCatch()
      }}
      onClick={(event) => {
        if (event.detail === 0) onCatch()
      }}
    >
      <span aria-hidden="true">{symbol}</span>
      <small aria-hidden="true">{survival && item.kind === 'coal' ? 'OUT' : points}</small>
    </button>
  )
}

type GiftCatchPlayerProps = {
  gameState: GameState
  now: number
  onUpdated: () => Promise<void>
}

export function GiftCatchPlayer({ gameState, now, onUpdated }: GiftCatchPlayerProps) {
  const [confirmed, setConfirmed] = useState<GiftCatchHit[]>([])
  const [pending, setPending] = useState<number[]>([])
  const [error, setError] = useState('')
  const inFlight = useRef(new Set<number>())
  const { round, gift_catch: catchState } = gameState

  if (!round?.starts_at || !catchState) return null

  const elapsed = now - Date.parse(round.starts_at)
  const remaining = secondsUntil(round.ends_at, now)
  const countdown = secondsUntil(round.starts_at, now)
  const hits = new Map([...catchState.own_hits, ...confirmed].map((hit) => [hit.number, hit.points]))
  const score = [...hits.values()].reduce((total, points) => total + (catchState.survival ? Math.max(0, points) : points), 0)
  const survival = Boolean(catchState.survival)
  const eliminated = survival && (catchState.own_eliminated || confirmed.some((hit) => hit.points === -2))
  const items = catchState.items.filter((item) =>
    elapsed >= item.spawn_ms && elapsed < item.spawn_ms + item.fall_ms &&
    !hits.has(item.number) && !pending.includes(item.number),
  )

  async function catchItem(item: GiftCatchItem) {
    if (!round || eliminated || inFlight.current.has(item.number) || hits.has(item.number)) return
    inFlight.current.add(item.number)
    setPending((current) => [...current, item.number])
    setError('')
    try {
      const hit = await catchGiftItem(round.id, item.number)
      setConfirmed((current) => [...current, hit])
      if (survival && hit.points === -2) await onUpdated()
    } catch (cause) {
      const message = errorMessage(cause)
      if (!message.includes('não está mais disponível') && !message.includes('ainda não começou a cair') && !message.includes('eliminado')) {
        setError(message)
      }
    } finally {
      inFlight.current.delete(item.number)
      setPending((current) => current.filter((number) => number !== item.number))
    }
  }

  return (
    <section className="game-player gift-catch">
      <h2>Gift Catch</h2>
      <div className="gift-catch__status">
        <span>Pontos <strong>{score}</strong></span>
        {countdown > 0 ? (
          <span>Começa em <strong>{countdown}</strong></span>
        ) : survival ? (
          <span>Jogadores restantes <strong>{catchState.active_count ?? 0}</strong></span>
        ) : (
          <span>Tempo <strong>{remaining}</strong></span>
        )}
      </div>
      <div className="gift-catch__field" aria-label="Presentes caindo">
        {countdown > 0 ? (
          null
        ) : eliminated ? (
          <strong className="gift-catch__message">Sua coleta terminou. Seus pontos estão garantidos!</strong>
        ) : !survival && remaining === 0 ? (
          <strong className="gift-catch__message">Tempo esgotado!</strong>
        ) : (
          items.map((item) => (
            <FallingGift key={item.number} item={item} elapsed={elapsed} survival={survival} onCatch={() => void catchItem(item)} />
          ))
        )}
      </div>
      <p className="gift-catch__legend">🎁 +1 · Dourado +3 · 🪨 {survival ? 'Elimina' : '−2'}</p>
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
