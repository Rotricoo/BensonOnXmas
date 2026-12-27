import { useRef, useState } from 'react'
import { passBomb, secondsUntil } from '../../../lib/games'
import type { GameState } from '../../../lib/games'
import type { Player } from '../../../lib/rooms'
import { errorMessage } from '../../../lib/supabase'

type BombPlayerProps = {
  gameState: GameState
  players: Player[]
  player: Player
  now: number
  onUpdated: () => Promise<void>
}

export function BombPlayer({ gameState, players, player, now, onUpdated }: BombPlayerProps) {
  const { round, bomb } = gameState
  const [pendingTurn, setPendingTurn] = useState<number | null>(null)
  const [error, setError] = useState('')
  const passing = useRef(false)

  if (!round || !bomb) return null

  const active = bomb.active_player_ids.includes(player.id)
  const hasBomb = bomb.holder_player_id === player.id
  const holder = players.find((item) => item.id === bomb.holder_player_id)
  const countdown = secondsUntil(bomb.ready_at, now)
  const targets = players.filter((item) => item.id !== player.id && bomb.active_player_ids.includes(item.id))

  async function handlePass(target: Player) {
    if (!round || !bomb || passing.current) return
    passing.current = true
    setPendingTurn(bomb.turn_number)
    setError('')
    try {
      await passBomb(round.id, target.id, bomb.turn_number)
      await onUpdated()
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      passing.current = false
      setPendingTurn(null)
    }
  }

  return (
    <section className="game-player bomb-player">
      <h2>Pass the Bomb</h2>
      <p>{bomb.active_player_ids.length} jogadores restantes</p>
      {!active ? (
        <>
          <span className="bomb-player__symbol" aria-hidden="true">💥</span>
          <h2>Você foi eliminado!</h2>
          <p>Aguarde o vencedor.</p>
        </>
      ) : countdown > 0 ? (
        <>
          <strong className="game-player__timer">{countdown}</strong>
          <p>Prepare-se!</p>
        </>
      ) : hasBomb ? (
        <>
          <span className="bomb-player__symbol bomb-player__symbol--live" aria-hidden="true">💣</span>
          <h2>Você está com a bomba!</h2>
          <p>Passe antes que exploda.</p>
          <div className="bomb-player__targets">
            {targets.map((target) => (
              <button type="button" key={target.id} disabled={pendingTurn === bomb.turn_number} onClick={() => void handlePass(target)}>
                {target.photo && <img src={target.photo} alt="" />}
                <span>{target.name}</span>
              </button>
            ))}
          </div>
        </>
      ) : (
        <>
          <span className="bomb-player__symbol" aria-hidden="true">💣</span>
          <h2>{holder?.name ?? 'Outro jogador'} está com a bomba</h2>
          <p>Fique alerta. Você pode ser o próximo!</p>
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
