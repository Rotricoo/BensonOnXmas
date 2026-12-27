import { useState } from 'react'
import type { FormEvent } from 'react'
import type { GameRound } from '../../../lib/games'
import { secondsUntil, submitMysteryNumber } from '../../../lib/games'
import { errorMessage } from '../../../lib/supabase'

type MysteryNumberPlayerProps = {
  round: GameRound
  ownGuess: number | null
  now: number
  onUpdated: () => Promise<void>
}

export function MysteryNumberPlayer({ round, ownGuess, now, onUpdated }: MysteryNumberPlayerProps) {
  const maxNumber = round.phase === 2 ? 200 : 100
  const [guess, setGuess] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState('')

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (submitting) return
    const number = Number(guess)
    if (!Number.isInteger(number) || number < 1 || number > maxNumber) return

    setSubmitting(true)
    setError('')
    try {
      await submitMysteryNumber(round.id, number)
      await onUpdated()
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setSubmitting(false)
    }
  }

  const countdown = secondsUntil(round.starts_at, now)
  const remaining = secondsUntil(round.ends_at, now)

  return (
    <section className="game-player">
      <h2>Mystery Number</h2>
      <strong className="game-player__timer">{countdown || remaining}</strong>
      {countdown > 0 ? (
        <p>Prepare-se para jogar.</p>
      ) : ownGuess !== null ? (
        <p role="status">Seu palpite é <strong>{ownGuess}</strong>. Aguardando o resultado…</p>
      ) : remaining === 0 ? (
        <p role="status">Tempo esgotado! Aguardando o resultado…</p>
      ) : (
        <form className="game-player__form" onSubmit={submit}>
          <label className="player-profile__field">
            Escolha um número de 1 a {maxNumber}
            <input required type="number" min={1} max={maxNumber} step={1} inputMode="numeric" value={guess} onChange={(event) => setGuess(event.target.value)} />
          </label>
          <button className="button" type="submit" disabled={submitting || !guess}>Enviar palpite</button>
        </form>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
