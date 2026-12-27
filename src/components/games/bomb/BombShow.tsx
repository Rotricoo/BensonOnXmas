import { secondsUntil } from '../../../lib/games'
import type { GameState } from '../../../lib/games'
import type { Player } from '../../../lib/rooms'

type BombShowProps = {
  gameState: GameState
  players: Player[]
  now: number
}

export function BombShow({ gameState, players, now }: BombShowProps) {
  const { round, bomb } = gameState
  if (!round || !bomb) return null

  const holder = players.find((player) => player.id === bomb.holder_player_id)
  const eliminated = players.find((player) => player.id === bomb.last_eliminated_player_id)
  const countdown = secondsUntil(bomb.ready_at, now)

  return (
    <section className="game-show bomb-show" aria-label="Pass the Bomb">
      <p className="game-show__eyebrow">Rodada {round.round_number} · {bomb.active_player_ids.length} jogadores restantes</p>
      <h2>Pass the Bomb</h2>
      <span className={`bomb-show__symbol${countdown ? '' : ' bomb-show__symbol--live'}`} aria-hidden="true">
        {countdown && eliminated ? '💥' : '💣'}
      </span>
      {countdown ? (
        <h2>{eliminated ? `${eliminated.name} foi eliminado!` : `Preparem-se! ${countdown}`}</h2>
      ) : (
        <h2>{holder?.name ?? 'Jogador'} está com a bomba!</h2>
      )}
      <div className="bomb-show__players">
        {players.map((player) => {
          const active = bomb.active_player_ids.includes(player.id)
          const holding = active && bomb.holder_player_id === player.id
          return (
            <span key={player.id} className={`bomb-show__player${holding ? ' bomb-show__player--holder' : ''}${active ? '' : ' bomb-show__player--out'}`}>
              {holding ? '💣 ' : ''}{player.name}{active ? '' : ' · OUT'}
            </span>
          )
        })}
      </div>
    </section>
  )
}
