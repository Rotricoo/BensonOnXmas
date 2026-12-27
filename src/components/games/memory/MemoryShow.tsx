import { secondsUntil } from '../../../lib/games'
import type { GameState } from '../../../lib/games'
import { MemorySequence } from './MemorySequence'

type MemoryShowProps = {
  gameState: GameState
  now: number
}

export function MemoryShow({ gameState, now }: MemoryShowProps) {
  const memory = gameState.memory
  if (!memory) return null

  const countdown = secondsUntil(memory.study_starts_at, now)
  const studying = now < Date.parse(memory.study_ends_at)
  const remaining = secondsUntil(studying ? memory.study_ends_at : memory.answer_ends_at, now)

  return (
    <section className="game-show" aria-label="Christmas Memory">
      <p className="game-show__eyebrow">Nível {memory.level} · {gameState.participant_count} jogadores restantes</p>
      <h2>Christmas Memory</h2>
      {countdown > 0 ? (
        <>
          <strong className="game-show__timer">{countdown}</strong>
          <p>Memorizem todos os símbolos na ordem. Depois repitam no celular.</p>
        </>
      ) : studying ? (
        <>
          <p>Memorizem esta sequência!</p>
          {memory.sequence ? <MemorySequence symbols={memory.sequence} /> : <p>Carregando sequência…</p>}
          <strong className="game-show__timer">{remaining}</strong>
        </>
      ) : (
        <>
          <MemorySequence symbols={Array.from({ length: memory.sequence_length }, () => null)} />
          <strong className="game-show__timer">{remaining}</strong>
          <p>Recriem a sequência no celular.</p>
          <p>{gameState.submitted_count} / {gameState.participant_count} sequências enviadas</p>
        </>
      )}
    </section>
  )
}
