import type { GameState } from '../../../lib/games'
import { secondsUntil } from '../../../lib/games'
import type { Player } from '../../../lib/rooms'

type GiftCatchShowProps = {
  gameState: GameState
  players: Player[]
  now: number
}

export function GiftCatchShow({ gameState, players, now }: GiftCatchShowProps) {
  const { round, gift_catch: catchState } = gameState
  if (!round || !catchState) return null

  const countdown = secondsUntil(round.starts_at, now)
  const remaining = secondsUntil(round.ends_at, now)
  const survival = Boolean(catchState.survival)

  return (
    <section className="game-show gift-catch-show" aria-label="Gift Catch">
      <p className="game-show__eyebrow">Rodada {round.round_number}</p>
      <h2>Gift Catch</h2>
      <strong className="game-show__timer">{countdown || (survival ? catchState.active_count : remaining)}</strong>
      <p>{countdown ? 'Preparem-se!' : survival ? 'Jogadores restantes · Evitem o carvão!' : 'Peguem os presentes pelo celular. Evitem o carvão!'}</p>
      <div className="gift-catch-show__scores" aria-label="Pontuação ao vivo">
        {catchState.scores.map((entry) => (
          <div key={entry.player_id} className={`gift-catch-show__score${entry.eliminated ? ' gift-catch-show__score--eliminated' : ''}`}>
            <span>{players.find((player) => player.id === entry.player_id)?.name ?? 'Jogador'}</span>
            <strong>{entry.eliminated ? `${entry.score} · OUT` : entry.score}</strong>
          </div>
        ))}
      </div>
    </section>
  )
}
