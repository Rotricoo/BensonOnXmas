import type { GameState } from '../../lib/games'
import { miniGames, secondsUntil } from '../../lib/games'
import { GameRoulette } from './GameRoulette'
import { QuizShow } from './quiz/QuizShow'
import { QuizResultShow } from './quiz/QuizResultShow'
import { SantaShow } from './santa-says/SantaShow'
import { BombShow } from './bomb/BombShow'
import { GiftCatchShow } from './gift-catch/GiftCatchShow'
import { MemoryShow } from './memory/MemoryShow'
import { MemorySequence } from './memory/MemorySequence'
import type { Player } from '../../lib/rooms'

type GameShowProps = {
  gameState: GameState
  players: Player[]
  now: number
}

export function GameShow({ gameState, players, now }: GameShowProps) {
  const { round, catalog, submitted_count: submitted, participant_count: participants } = gameState
  if (!round) return null

  if (round.status === 'roulette') {
    return <GameRoulette round={round} catalog={catalog} now={now} />
  }

  if (round.status === 'playing') {
    if (round.game_key === 'christmas_memory') return <MemoryShow gameState={gameState} now={now} />
    if (round.game_key === 'christmas_quiz') return <QuizShow gameState={gameState} players={players} now={now} />
    if (round.game_key === 'santa_says') return <SantaShow gameState={gameState} now={now} />
    if (round.game_key === 'pass_the_bomb') return <BombShow gameState={gameState} players={players} now={now} />
    if (round.game_key === 'gift_catch') return <GiftCatchShow gameState={gameState} players={players} now={now} />

    const countdown = secondsUntil(round.starts_at, now)
    const remaining = secondsUntil(round.ends_at, now)
    return (
      <section className="game-show" aria-label={miniGames[round.game_key]}>
        <p className="game-show__eyebrow">Rodada {round.round_number}</p>
        <h2>{miniGames[round.game_key]}</h2>
        <strong className="game-show__timer">{countdown ? countdown : remaining}</strong>
        <p>{countdown ? 'Preparem-se' : 'Enviem o palpite pelo celular.'}</p>
        <p>{submitted} / {participants} palpites enviados</p>
      </section>
    )
  }

  if (round.game_key === 'christmas_quiz' && round.quiz_review_status) {
    if (round.quiz_review_status === 'dismissed') return null
    if (round.quiz_review_status === 'visible' && round.result && 'quiz_scores' in round.result) {
      return <QuizResultShow result={round.result} players={players} winnerId={round.winner_player_id} />
    }
    return <section className="game-show game-show--result"><h2>Christmas Quiz</h2><p>Todas as respostas foram registradas. Aguardem o resultado!</p></section>
  }

  if (!round.completed_at || now - Date.parse(round.completed_at) > 8000) return null
  const winner = players.find((player) => player.id === round.winner_player_id)
  const result = round.result

  return (
    <section className="game-show game-show--result" aria-label="Resultado do minigame">
      {result && 'secret_number' in result && (
        <>
          <p className="game-show__eyebrow">O número secreto era</p>
          <strong className="game-show__timer">{result.secret_number}</strong>
        </>
      )}
      {result && 'final_level' in result && (
        <>
          <p className="game-show__eyebrow">A sequência final foi</p>
          <MemorySequence symbols={result.sequence} />
        </>
      )}
      {result && 'winner_score' in result && (
        <>
          <p className="game-show__eyebrow">Pontuação vencedora</p>
          <strong className="game-show__timer">{result.winner_score ?? 0}</strong>
        </>
      )}
      {result && 'bomb_eliminations' in result && <p className="game-show__eyebrow">Último sobrevivente</p>}
      {result && 'santa_commands' in result && <p className="game-show__eyebrow">Santa Says · {result.santa_commands} comandos</p>}
      {result && 'quiz_scores' in result && (
        <>
          <p className="game-show__eyebrow">Christmas Quiz · Pontuação final</p>
          <div className="quiz-show__results">{result.quiz_scores.map((entry) => <div key={entry.player_id}>
            <strong>{players.find((player) => player.id === entry.player_id)?.name}</strong><span>{entry.score}/{result.quiz_questions} · {entry.correct_seconds?.toFixed(2) ?? '–'}s</span>
          </div>)}</div>
        </>
      )}
      {winner ? (
        <>
          <h2>{winner.name} venceu! ★</h2>
          {result && 'winner_guess' in result && <p>Palpite {result.winner_guess}</p>}
          {result && 'winner_level' in result && result.winner_level && (
            <p>Nível {result.winner_level} · {result.winner_correct_positions}/{result.winner_level + 3} corretos</p>
          )}
          <p>“{winner.victory_phrase}”</p>
        </>
      ) : <h2>Sem vencedor nesta rodada</h2>}
    </section>
  )
}
