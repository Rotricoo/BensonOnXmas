import { useState } from 'react'
import { memorySymbols, secondsUntil, submitMemorySequence } from '../../../lib/games'
import type { GameState, MemorySymbol } from '../../../lib/games'
import { errorMessage } from '../../../lib/supabase'
import { MemorySequence } from './MemorySequence'

type MemoryPlayerProps = {
  gameState: GameState
  now: number
  onUpdated: () => Promise<void>
}

export function MemoryPlayer({ gameState, now, onUpdated }: MemoryPlayerProps) {
  const [answer, setAnswer] = useState<MemorySymbol[]>([])
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState('')
  const { round, memory } = gameState

  if (!round || !memory) return null

  const countdown = secondsUntil(memory.study_starts_at, now)
  const studying = now < Date.parse(memory.study_ends_at)
  const remaining = secondsUntil(studying ? memory.study_ends_at : memory.answer_ends_at, now)

  async function submit() {
    if (!round || !memory || answer.length !== memory.sequence_length || submitting) return
    setSubmitting(true)
    setError('')
    try {
      await submitMemorySequence(round.id, memory.level, answer)
      await onUpdated()
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setSubmitting(false)
    }
  }

  if (!memory.is_active) {
    return (
      <section className="game-player">
        <h2>Christmas Memory</h2>
        <p>Você foi eliminado deste minigame. Torça pelos outros!</p>
        <p>Nível {memory.level} · {gameState.participant_count} jogadores restantes</p>
      </section>
    )
  }

  return (
    <section className="game-player">
      <h2>Christmas Memory</h2>
      <p>Nível {memory.level} · {memory.sequence_length} símbolos</p>
      <strong className="game-player__timer">{countdown || remaining}</strong>
      {countdown > 0 ? (
        <p>Prepare-se. Olhe para a TV!</p>
      ) : studying ? (
        <p>Memorize a sequência na TV.</p>
      ) : memory.own_answer ? (
        <>
          <MemorySequence symbols={memory.own_answer} />
          <p role="status">Sequência enviada. Aguardando os outros jogadores…</p>
        </>
      ) : remaining === 0 ? (
        <p role="status">Tempo esgotado!</p>
      ) : (
        <>
          <p>Recrie a sequência na ordem correta.</p>
          <MemorySequence symbols={Array.from({ length: memory.sequence_length }, (_, index) => answer[index] ?? null)} />
          <div className="memory-buttons">
            {(Object.keys(memorySymbols) as MemorySymbol[]).map((symbol) => (
              <button
                key={symbol}
                className="memory-buttons__symbol"
                type="button"
                aria-label={memorySymbols[symbol].label}
                disabled={submitting || answer.length >= memory.sequence_length}
                onClick={() => setAnswer((current) => current.length < memory.sequence_length ? [...current, symbol] : current)}
              >
                {memorySymbols[symbol].emoji}
              </button>
            ))}
          </div>
          <div className="memory-buttons__actions">
            <button className="button button--secondary" type="button" disabled={submitting || answer.length === 0} onClick={() => setAnswer((current) => current.slice(0, -1))}>Desfazer</button>
            <button className="button" type="button" disabled={submitting || answer.length !== memory.sequence_length} onClick={() => void submit()}>Enviar sequência</button>
          </div>
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
