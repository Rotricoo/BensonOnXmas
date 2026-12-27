import { miniGames } from '../../lib/games'
import type { GameState } from '../../lib/games'
import { rewards } from '../../lib/gifts'
import type { Gift, GiftState } from '../../lib/gifts'
import type { Player } from '../../lib/rooms'

type HostHistoryProps = {
  gameState: GameState
  giftState: GiftState
  players: Player[]
}

export function HostHistory({ gameState, giftState, players }: HostHistoryProps) {
  const playerName = (id: string | null) => players.find((player) => player.id === id)?.name ?? 'Sem vencedor'
  const available = giftState.gifts.filter((gift) => !gift.owner_player_id && !giftState.bonus_gifts?.some((extra) => extra.number === gift.number))
  function assignment(gifts: Gift[]) {
    return gifts.filter((gift) => gift.owner_player_id).map((gift) => `${playerName(gift.owner_player_id)} · Gift ${gift.number}`).join(' | ')
  }

  const events = [
    ...(gameState.history ?? []).map((game, index) => ({
      id: `game-${index}`,
      time: game.completed_at ?? '',
      title: `Round ${game.phase} · Game ${game.phase === 2 ? (game.round_number ?? index + 1) - 6 : game.round_number ?? index + 1} · ${miniGames[game.game_key]}`,
      text: `${playerName(game.winner_player_id)}${game.winner_player_id ? ' venceu! ★' : ''}`,
      snapshot: game.gift_snapshot,
      performances: game.performances,
      quizReport: game.quiz_report,
    })),
    ...(giftState.mission_history ?? []).map((mission) => ({
      id: mission.id,
      time: mission.resolved_at ?? mission.created_at ?? '',
      title: rewards[mission.reward_type].title,
      text: mission.result ?? `${playerName(mission.winner_player_id)} recebeu esta missão.`,
      snapshot: mission.gift_snapshot,
      performances: undefined,
      quizReport: undefined,
    })),
  ].sort((first, second) => second.time.localeCompare(first.time))

  return (
    <section className="panel__section host-history">
      <h2>Histórico do jogo</h2>
      {giftState.drawn_at && <div className="host-history__overview">
        <strong>Presentes agora</strong>
        <p>{assignment(giftState.gifts)}</p>
        <p>Disponíveis: {available.length ? available.map((gift) => `Gift ${gift.number}`).join(' · ') : 'Nenhum'}</p>
        {giftState.bonus_gifts?.length ? <p>Extras: {giftState.bonus_gifts.map((gift) => `${playerName(gift.owner_player_id)} · Gift ${gift.number}`).join(' | ')}</p> : null}
      </div>}
      {events.length ? (
        <ol className="host-history__events">
          {events.map((event) => (
            <li key={event.id}>
              <strong>{event.title}</strong><p>{event.text}</p>
              {event.performances?.length ? <details><summary>Desempenho dos jogadores</summary><ul>{event.performances.map((entry) => <li key={entry.player_id}>{playerName(entry.player_id)} · {entry.detail}</li>)}</ul></details> : null}
              {event.quizReport?.length ? <details><summary>Respostas e tempos do quiz</summary>
                <div className="host-history__table"><table><thead><tr><th>Pergunta</th>{players.map((player) => <th key={player.id}>{player.name}</th>)}</tr></thead><tbody>{event.quizReport.map((question) => <tr key={question.number}><th>{question.number}. {question.question}</th>{players.map((player) => {
                  const answer = question.answers?.find((entry) => entry.player_id === player.id)
                  return <td key={player.id}>{answer ? `${answer.correct ? '✓' : '✕'} ${answer.seconds.toFixed(2)}s` : '—'}</td>
                })}</tr>)}</tbody></table></div>
              </details> : null}
              {event.snapshot && <details><summary>Presentes neste momento</summary><p>{assignment(event.snapshot)}</p><p>Disponíveis: {event.snapshot.filter((gift) => !gift.owner_player_id).map((gift) => `Gift ${gift.number}`).join(' · ') || 'Nenhum'}</p></details>}
            </li>
          ))}
        </ol>
      ) : <p className="panel__note">As vitórias e trocas aparecerão aqui automaticamente.</p>}
    </section>
  )
}
