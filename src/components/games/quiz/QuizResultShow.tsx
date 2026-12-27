import type { QuizResult } from '../../../lib/games'
import type { Player } from '../../../lib/rooms'

type QuizResultShowProps = {
  result: QuizResult
  players: Player[]
  winnerId: string | null
}

export function QuizResultShow({ result, players, winnerId }: QuizResultShowProps) {
  const scores = result.quiz_scores
  const questions = result.quiz_report ?? []
  const winner = players.find((player) => player.id === winnerId)
  const playerName = (id: string) => players.find((player) => player.id === id)?.name ?? 'Jogador'

  return (
    <section className="quiz-review" aria-label="Resultado detalhado do Christmas Quiz">
      <header className="quiz-review__heading">
        <h2>Christmas Quiz · Resultado</h2>
        <p>{winner ? `🏆 ${winner.name} venceu!` : 'Ninguém acertou nesta rodada.'}</p>
      </header>
      <table className="quiz-review__table">
        <colgroup><col className="quiz-review__number" /><col className="quiz-review__answer" />{scores.map((score) => <col key={score.player_id} />)}</colgroup>
        <thead><tr><th scope="col">P</th><th scope="col">Resposta certa</th>{scores.map((score) => <th key={score.player_id} scope="col" className={score.player_id === winnerId ? 'quiz-review__winner' : ''}>{playerName(score.player_id)}</th>)}</tr></thead>
        <tbody>
          {questions.map((question) => <tr key={question.number}>
            <th scope="row">{question.number}</th><td className="quiz-review__correct-answer">{question.correct_answer}</td>
            {scores.map((score) => {
              const answer = question.answers?.find((entry) => entry.player_id === score.player_id)
              return <td key={score.player_id} className={answer?.correct ? 'quiz-review__correct' : 'quiz-review__incorrect'}>
                <span aria-label={answer?.correct ? 'Correta' : answer ? 'Incorreta' : 'Sem resposta'}>{answer?.correct ? '✓' : '✕'}</span>{' '}{answer ? `${answer.seconds.toFixed(2)}s` : '—'}
              </td>
            })}
          </tr>)}
        </tbody>
        <tfoot>
          <tr><th scope="row" colSpan={2}>Acertos</th>{scores.map((score) => <td key={score.player_id}>{score.score}/{result.quiz_questions}</td>)}</tr>
          <tr><th scope="row" colSpan={2}>Tempo dos acertos</th>{scores.map((score) => <td key={score.player_id}>{score.correct_seconds?.toFixed(2) ?? '—'}s</td>)}</tr>
        </tfoot>
      </table>
      <p className="quiz-review__rule">Mais acertos vence. No empate, vale o menor tempo total das respostas corretas.</p>
    </section>
  )
}
