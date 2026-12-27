import { useRef, useState } from 'react'
import { secondsUntil, submitQuizAnswer } from '../../../lib/games'
import type { GameState } from '../../../lib/games'
import { errorMessage } from '../../../lib/supabase'
import { QuizArtwork } from './QuizArtwork'

type QuizPlayerProps = {
  gameState: GameState
  now: number
  onUpdated: () => Promise<void>
}

export function QuizPlayer({ gameState, now, onUpdated }: QuizPlayerProps) {
  const { quiz, round } = gameState
  const [choice, setChoice] = useState<number | null>(null)
  const [error, setError] = useState('')
  const [sending, setSending] = useState(false)
  const submitting = useRef(false)
  if (!quiz || !round) return null

  if (quiz.eligible === false) return <section className="game-player"><h2>Christmas Quiz</h2><p>Acompanhe o jogo na TV.</p></section>

  const countdown = secondsUntil(quiz.starts_at, now)
  const remaining = secondsUntil(quiz.answer_ends_at, now)
  const revealed = quiz.correct_option !== null
  const selected = quiz.own_answer ?? choice

  async function submit(option: number) {
    if (!quiz || !round || selected !== null || submitting.current) return
    submitting.current = true
    setChoice(option)
    setSending(true)
    setError('')
    try {
      const accepted = await submitQuizAnswer(round.id, quiz.number, option)
      if (!accepted) {
        setChoice(null)
        setError('A resposta não chegou dentro do tempo desta pergunta.')
      }
      await onUpdated()
    } catch (cause) {
      setChoice(null)
      setError(errorMessage(cause))
    } finally {
      submitting.current = false
      setSending(false)
    }
  }

  return (
    <section className="game-player quiz-player">
      <h2>Christmas Quiz</h2>
      <p>Pergunta {quiz.number}/{quiz.total} · Pontos {quiz.own_score}</p>
      {countdown ? (
        <>
          <strong className="game-player__timer">{countdown}</strong>
          <p>Prepare-se!</p>
        </>
      ) : (
        <>
          <h3>{quiz.question}</h3>
          {quiz.artwork === 'abaporu' && <QuizArtwork revealed={revealed} />}
          <div className="quiz-player__options">
            {quiz.options.map((option, index) => {
              const number = index + 1
              const correct = revealed && number === quiz.correct_option
              const wrong = revealed && number === selected && number !== quiz.correct_option
              return (
                <button
                  type="button"
                  key={option}
                  className={`quiz-player__option${selected === number ? ' quiz-player__option--selected' : ''}${correct ? ' quiz-player__option--correct' : ''}${wrong ? ' quiz-player__option--wrong' : ''}`}
                  disabled={revealed || !remaining || selected !== null}
                  onClick={() => void submit(number)}
                >
                  <span>{String.fromCharCode(65 + index)}</span>
                  {option}
                  {correct && <span aria-label="Resposta correta">✓</span>}
                  {wrong && <span aria-label="Resposta incorreta">✕</span>}
                </button>
              )
            })}
          </div>
          <p role="status">
            {revealed
              ? quiz.own_answer === quiz.correct_option ? 'Correto! +1 ponto' : quiz.own_answer === null ? 'Tempo esgotado!' : 'Resposta incorreta'
              : sending ? 'Enviando resposta…' : selected !== null ? 'Resposta registrada!' : remaining ? `${remaining}s restantes` : 'Conferindo respostas…'}
          </p>
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
