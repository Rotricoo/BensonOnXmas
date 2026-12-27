import { santaSymbols, secondsUntil } from '../../../lib/games'
import type { GameState } from '../../../lib/games'

type SantaShowProps = {
  gameState: GameState
  now: number
}

export function SantaShow({ gameState, now }: SantaShowProps) {
  const { santa } = gameState
  if (!santa) return null

  const countdown = secondsUntil(santa.starts_at, now)
  const remaining = secondsUntil(santa.ends_at, now)
  const symbol = santa.symbol ? santaSymbols[santa.symbol] : null

  return (
    <section className="game-show santa-show" aria-label="Santa Says">
      <p className="game-show__eyebrow">{santa.number === 0 ? 'Rodada treino · sem eliminação e sem pontos' : `Comando ${santa.number} · ${santa.active_count} jogadores restantes`}</p>
      <h2>Santa Says</h2>
      {countdown ? (
        <>
          <p className="santa-show__waiting">Próximo comando em {countdown}s</p>
          <p>Com “Santa says”, toquem antes do tempo terminar. Sem “Santa says”, fiquem parados!</p>
        </>
      ) : remaining && symbol ? (
        <>
          <h2>{santa.obey ? 'Santa says: toque' : 'Toque'} no símbolo {symbol.label.toLowerCase()}!</h2>
          <span className="santa-show__symbol" aria-hidden="true">{symbol.emoji}</span>
          <div className="santa-show__timing">
            <strong>TEMPO DE RESPOSTA</strong>
            <span>{remaining}s</span>
          </div>
        </>
      ) : (
        <p>Conferindo respostas…</p>
      )}
    </section>
  )
}
