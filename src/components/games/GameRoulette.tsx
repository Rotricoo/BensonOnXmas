import { useState } from 'react'
import type { CSSProperties } from 'react'
import { gameInstructions, getRouletteFrame, miniGames, rouletteSpinDuration } from '../../lib/games'
import type { CatalogGame, GameRound, RouletteFrame } from '../../lib/games'

type GameRouletteProps = {
  round: GameRound
  catalog: CatalogGame[]
  now: number
}

type RouletteDiscProps = {
  round: GameRound
  catalog: CatalogGame[]
  frame: RouletteFrame
}

function RouletteDisc({ round, catalog, frame }: RouletteDiscProps) {
  const [animationOffset] = useState(() => Math.min(frame.elapsed, rouletteSpinDuration))
  const segmentAngle = 360 / catalog.length

  function landingAngle(game: GameRound['game_key']) {
    const index = catalog.findIndex((item) => item.key === game)
    return (360 - (index * segmentAngle + segmentAngle / 2)) % 360
  }

  const start = frame.previousGame ? landingAngle(frame.previousGame) : 0
  const destination = landingAngle(frame.game)
  const fallback = frame.index === 2 && round.roulette_attempts?.length === 3
  const rotation = start + (fallback ? 0 : 360 * 4) + ((destination - start + 360) % 360)

  return (
    <div
      className={`roulette-wheel__disc${frame.phase === 'spinning' ? ' roulette-wheel__disc--spinning' : ''}`}
      style={{
        '--wheel-start': `${start}deg`,
        '--wheel-rotation': `${rotation}deg`,
        '--wheel-delay': `-${animationOffset}ms`,
      } as CSSProperties}
    >
      {catalog.map((game, position) => {
        const angle = position * segmentAngle + segmentAngle / 2
        const alreadyPlayed = game.used && game.key !== round.game_key
        return (
          <span
            key={game.key}
            className={`roulette-wheel__label${game.enabled ? '' : ' roulette-wheel__label--locked'}${alreadyPlayed ? ' roulette-wheel__label--played' : ''}`}
            style={{ '--segment-angle': `${angle}deg` } as CSSProperties}
          >
            {miniGames[game.key].split(" ").map((word) => <span key={word}>{word}</span>)}
          </span>
        )
      })}
    </div>
  )
}

export function GameRoulette({ round, catalog, now }: GameRouletteProps) {
  const frame = getRouletteFrame(round, now)
  const selected = frame.phase === 'selected' || frame.phase === 'landed'

  return (
    <section className="game-show game-show--roulette" aria-label="Roleta dos minigames">
      <div className="roulette-wheel">
        <div className="roulette-wheel__pointer" />
        <RouletteDisc key={`${round.id}-${frame.index}`} round={round} catalog={catalog} frame={frame} />
      </div>
      <div>
        <p className="game-show__eyebrow">{round.phase === 2 ? "Disputa extra" : `Rodada ${round.round_number}`}</p>
        <h2>{frame.phase === 'spinning' ? (frame.index === 2 ? 'Próximo jogo disponível…' : frame.index > 0 ? 'Girando novamente…' : 'Girando…') : miniGames[frame.game]}</h2>
        {frame.phase === 'rejected' && <p className="game-show__reroll">Já jogado! Girando novamente.</p>}
        {selected && <p className="game-show__instructions">{frame.game === "mystery_number" && round.phase === 2 ? "Adivinhe um número de 1 a 200. O palpite mais próximo vence!" : gameInstructions[frame.game]}</p>}
      </div>
    </section>
  )
}
