import { useRef, useState } from 'react'
import { memorySymbols, santaSymbols, secondsUntil, submitSantaAnswer } from '../../../lib/games'
import type { GameState, SantaSymbol } from '../../../lib/games'
import { errorMessage } from '../../../lib/supabase'

type SantaPlayerProps = {
  gameState: GameState
  now: number
  onUpdated: () => Promise<void>
}

export function SantaPlayer({ gameState, now, onUpdated }: SantaPlayerProps) {
  const { round, santa } = gameState
  const [answer, setAnswer] = useState<SantaSymbol | null>(null)
  const [error, setError] = useState('')
  const submitting = useRef(false)

  if (!round || !santa) return null

  const countdown = secondsUntil(santa.starts_at, now)
  const remaining = secondsUntil(santa.ends_at, now)
  const selected = santa.own_answer ?? answer
  const symbols = round.phase === 2 ? santaSymbols : memorySymbols

  async function submit(symbol: SantaSymbol) {
    if (!round || !santa || selected || submitting.current) return
    submitting.current = true
    setAnswer(symbol)
    setError('')
    try {
      const accepted = await submitSantaAnswer(round.id, santa.number, symbol)
      if (!accepted) setAnswer(null)
      await onUpdated()
    } catch (cause) {
      setAnswer(null)
      setError(errorMessage(cause))
    } finally {
      submitting.current = false
    }
  }

  return (
    <section className="game-player santa-player">
      <h2>Santa Says</h2>
      <p>{santa.number === 0 ? 'Treino · sem pontos' : `Comando ${santa.number}`}</p>
      {!santa.own_active ? (
        <p>Você foi eliminado! Torça pelos outros jogadores.</p>
      ) : (
        <>
          <div className={`santa-player__timing${!countdown && remaining && !selected ? ' santa-player__timing--active' : ''}`}>
            {countdown ? 'Aguarde o comando na TV' : selected ? 'Resposta registrada' : remaining ? 'Toque agora, se Santa says!' : 'Tempo encerrado'}
            <span>{countdown || remaining}s</span>
          </div>
          <div className="santa-player__buttons">
            {(Object.keys(symbols) as SantaSymbol[]).map((symbol) => (
              <button
                key={symbol}
                className={`santa-player__button${selected === symbol ? ' santa-player__button--selected' : ''}`}
                type="button"
                disabled={Boolean(countdown || !remaining || selected)}
                onClick={() => void submit(symbol)}
              >
                <span aria-hidden="true">{santaSymbols[symbol].emoji}</span>
                <span className="visually-hidden">{santaSymbols[symbol].label}</span>
              </button>
            ))}
          </div>
          <p role="status">{selected ? 'Aguarde o próximo comando.' : countdown ? 'Espere os botões liberarem.' : remaining ? 'Sem “Santa says”, não toque.' : 'Aguarde o próximo comando.'}</p>
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
