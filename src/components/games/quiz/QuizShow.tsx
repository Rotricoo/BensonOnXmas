import type { GameState } from '../../../lib/games'
import type { Player } from '../../../lib/rooms'
import { secondsUntil } from '../../../lib/games'
import { QuizArtwork } from './QuizArtwork'

type QuizShowProps = {
  gameState: GameState
  players: Player[]
  now: number
}

export function QuizShow({ gameState, players, now }: QuizShowProps) {
  const { quiz, participant_count: participants } = gameState
  if (!quiz) return null

  const countdown = secondsUntil(quiz.starts_at, now)
  const remaining = secondsUntil(quiz.answer_ends_at, now)
  const revealed = quiz.correct_option !== null

  return (
    <section className="game-show quiz-show" aria-label="Christmas Quiz">
      <p className="game-show__eyebrow">Christmas Quiz · {quiz.number}/{quiz.total}</p>
      {countdown ? (
        <>
          <strong className="game-show__timer">{countdown}</strong>
          <p>Preparem-se!</p>
        </>
      ) : (
        <>
          <h2>{quiz.question}</h2>
          <div className={`quiz-show__content${quiz.artwork === 'abaporu' ? ' quiz-show__content--with-artwork' : ''}`}>
            {quiz.artwork === 'abaporu' && <QuizArtwork revealed={revealed} />}
            <div className="quiz-show__options">
              {quiz.options.map((option, index) => (
                <div key={option} className={`quiz-show__option${quiz.correct_option === index + 1 ? ' quiz-show__option--correct' : ''}`}>
                  <strong>{String.fromCharCode(65 + index)}</strong>
                  {option}{quiz.correct_option === index + 1 && ' ✓'}
                  {revealed && <small className="quiz-show__votes">{quiz.answers?.filter((answer) => answer.option === index + 1).map((answer) => <span key={answer.player_id}>{players.find((player) => player.id === answer.player_id)?.name}</span>)}</small>}
                </div>
              ))}
            </div>
          </div>
          {revealed ? <p>Resposta correta revelada!</p> : <p>{quiz.submitted_count}/{participants} responderam · {remaining}s restantes</p>}
        </>
      )}
    </section>
  )
}
