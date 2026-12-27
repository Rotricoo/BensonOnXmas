import type { GameState } from '../../lib/games'
import { gameInstructions, getRouletteFrame, miniGames } from '../../lib/games'
import type { Player } from '../../lib/rooms'
import { MemoryPlayer } from './memory/MemoryPlayer'
import { QuizPlayer } from './quiz/QuizPlayer'
import { SantaPlayer } from './santa-says/SantaPlayer'
import { BombPlayer } from './bomb/BombPlayer'
import { GiftCatchPlayer } from './gift-catch/GiftCatchPlayer'
import { MemorySequence } from './memory/MemorySequence'
import { MysteryNumberPlayer } from './mystery-number/MysteryNumberPlayer'

type GamePlayerProps = {
  gameState: GameState
  players: Player[]
  player: Player
  now: number
  onUpdated: () => Promise<void>
}

export function GamePlayer({ gameState, players, player, now, onUpdated }: GamePlayerProps) {
  const { round, own_guess: ownGuess, memory } = gameState
  if (!round) return null

  if (round.status === 'roulette') {
    const frame = getRouletteFrame(round, now)
    const selected = frame.phase === 'selected' || frame.phase === 'landed'
    return (
      <section className="game-player">
        <h2>{selected ? miniGames[round.game_key] : frame.phase === 'rejected' ? 'Já jogado!' : 'Girando a roleta…'}</h2>
        <p>{selected ? round.game_key === "mystery_number" && round.phase === 2 ? "Adivinhe um número de 1 a 200. O palpite mais próximo vence!" : round.game_key === 'santa_says' ? 'Veja as instruções na TV.' : round.game_key === 'gift_catch' ? <>Toque nos presentes para somar pontos.<br /><br /><strong className="game-player__warning">Cuidado:</strong> tocar no carvão encerra sua coleta.</> : gameInstructions[round.game_key] : 'Olhe para a TV!'}</p>
        {selected && round.game_key !== 'gift_catch' && <p>Aguardando o host iniciar.</p>}
      </section>
    )
  }

  if (round.status === 'completed') {
    if (round.game_key === 'christmas_quiz' && round.quiz_review_status === 'ready') {
      return <section className="game-player"><h2>Christmas Quiz</h2><p>Respostas registradas. Aguarde a tabela de resultados na TV!</p></section>
    }
    const winner = players.find((item) => item.id === round.winner_player_id)
    const result = round.result

    return (
      <section className="game-player game-player--result">
        <h2>{round.winner_player_id === player.id ? 'Você venceu! ★' : winner ? `${winner.name} venceu!` : 'Sem vencedor nesta rodada'}</h2>
        {result && 'secret_number' in result && (
          <>
            <p>O número secreto era <strong>{result.secret_number}</strong>.</p>
            {ownGuess !== null && <p>Seu palpite: {ownGuess}</p>}
          </>
        )}
        {result && 'winner_score' in result && (
          <>
            <p>Pontuação vencedora: <strong>{result.winner_score ?? 0}</strong></p>
            <p>Sua pontuação: {result.scores.find((entry) => entry.player_id === player.id)?.score ?? 0}</p>
          </>
        )}
        {result && 'quiz_scores' in result && (
          <p>Sua pontuação: {result.quiz_scores.find((entry) => entry.player_id === player.id)?.score ?? 0}/{result.quiz_questions} · {result.quiz_scores.find((entry) => entry.player_id === player.id)?.correct_seconds?.toFixed(2) ?? '–'}s nas respostas certas</p>
        )}
        {result && 'final_level' in result && (
          <>
            <p>A sequência final foi:</p>
            <MemorySequence symbols={result.sequence} />
            {memory?.eliminated_level && <p>Você chegou ao nível {memory.eliminated_level}.</p>}
          </>
        )}
      </section>
    )
  }

  if (round.game_key === 'christmas_quiz') {
    return <QuizPlayer key={`${round.id}-${gameState.quiz?.number}`} gameState={gameState} now={now} onUpdated={onUpdated} />
  }

  if (round.game_key === 'santa_says') {
    return <SantaPlayer key={`${round.id}-${gameState.santa?.number}`} gameState={gameState} now={now} onUpdated={onUpdated} />
  }

  if (round.game_key === 'pass_the_bomb') {
    return <BombPlayer gameState={gameState} players={players} player={player} now={now} onUpdated={onUpdated} />
  }

  if (round.game_key === 'gift_catch') {
    return <GiftCatchPlayer gameState={gameState} now={now} onUpdated={onUpdated} />
  }

  if (round.game_key === 'christmas_memory') {
    return <MemoryPlayer key={`${round.id}-${memory?.level}`} gameState={gameState} now={now} onUpdated={onUpdated} />
  }

  if (round.game_key === 'mystery_number') {
    return <MysteryNumberPlayer round={round} ownGuess={ownGuess} now={now} onUpdated={onUpdated} />
  }

  return null
}
