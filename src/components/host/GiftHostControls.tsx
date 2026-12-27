import { useRef, useState } from 'react'
import { drawGifts, drawBonusGiftEmergency, finishFinale, isActiveReward, resolveReward, rewards, setGiftReturn, startFinale } from '../../lib/gifts'
import type { GiftState } from '../../lib/gifts'
import { finishGiftCatchEmergency, getRouletteFrame, miniGames, secondsUntil, setQuizReview, spinRoulette, startGameRound, startSantaPractice } from '../../lib/games'
import type { GameState } from '../../lib/games'
import type { Player, Room } from '../../lib/rooms'
import { errorMessage } from '../../lib/supabase'

type GiftHostControlsProps = {
  room: Room
  players: Player[]
  giftState: GiftState
  gameState: GameState
  now: number
  onUpdated: () => Promise<void>
}

export function GiftHostControls({ room, players, giftState, gameState, now, onUpdated }: GiftHostControlsProps) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const requestId = useRef<string | null>(null)
  const { gifts, latest_reward: reward, drawn_at: drawnAt } = giftState
  const giftOwners = players.filter((player) => gifts.some((gift) => gift.owner_player_id === player.id))
  const winner = players.find((player) => player.id === reward?.winner_player_id)
  const { round } = gameState
  const hasAvailableGame = gameState.catalog.some((game) => game.enabled && !game.used)
  const bonus = room.finale_status === 'bonus'
  const completed = room.finale_status === 'completed'
  const finalists = giftState.bonus_finalists ?? []
  const hasRoundsLeft = bonus ? hasAvailableGame : !round || round.round_number < room.round_count
  const returnIds = giftState.return_player_ids ?? []
  const choosingExtras = Boolean(giftState.bonus_choice)
  const quizReview = round?.status === 'completed' && round.game_key === 'christmas_quiz' ? round.quiz_review_status : null

  async function runAction(action: () => Promise<void>) {
    if (busy) return
    setBusy(true)
    setError('')
    try {
      await action()
      await onUpdated()
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  async function spin() {
    const id = requestId.current ?? crypto.randomUUID()
    requestId.current = id
    await spinRoulette(room.code, id)
    requestId.current = null
  }

  return (
    <section className="gift-controls" aria-labelledby="gift-controls-title">
      <h2 id="gift-controls-title">Presentes e minigames</h2>

      {completed ? (
        <p>🎉 Natal recuperado! O ranking e os presentes finais estão na TV.</p>
      ) : !drawnAt ? (
        <>
          <p>{players.length} de {room.player_limit} jogadores entraram. O sorteio encerra as inscrições.</p>
          {players.length > 0 && <fieldset className="host-dashboard__private">
            <legend>Quem devolve o Gift no final?</legend>
            <p className="panel__note">Somente você vê. Marque os jogadores que receberão um presente separado.</p>
            {players.map((player) => <label key={player.id}>
              <input type="checkbox" checked={returnIds.includes(player.id)} disabled={busy} onChange={(event) => void runAction(() => setGiftReturn(room.code, player.id, event.target.checked))} />
              {player.name}
            </label>)}
          </fieldset>}
          <button type="button" disabled={busy || players.length < 2 || returnIds.length >= players.length} onClick={() => {
            if (players.length < room.player_limit && !window.confirm(`A sala ainda está incompleta (${players.length}/${room.player_limit}). Encerrar as inscrições e sortear agora?`)) return
            void runAction(() => drawGifts(room.code))
          }}>
            Sortear {players.length} presentes
          </button>
        </>
      ) : (
        <>
          <p>{giftOwners.length} distribuídos · {gifts.length - giftOwners.length - (giftState.bonus_gifts?.length ?? 0)} reservados</p>
          {bonus && <p><strong>Disputa dos extras</strong> · {finalists.length} finalistas · {gameState.catalog.filter((game) => game.used).length}/6 jogos</p>}
          {gifts.some((gift) => gift.owner_player_id === null && !giftState.bonus_gifts?.some((extra) => extra.number === gift.number)) && (
            <p>Reservados: {gifts.filter((gift) => gift.owner_player_id === null && !giftState.bonus_gifts?.some((extra) => extra.number === gift.number)).map((gift) => `Gift ${gift.number}`).join(', ')}</p>
          )}
          {bonus && round?.phase !== 2 && <p>Confira na TV os finalistas e a explicação da disputa antes de girar a roleta.</p>}
          {round && (quizReview === 'ready' || quizReview === 'visible') ? (
            <>
              <p>{quizReview === 'ready' ? 'Quiz concluído. Mostre a tabela quando estiver pronto.' : 'Tabela de resultados na TV.'}</p>
              <button type="button" disabled={busy} onClick={() => void runAction(() => setQuizReview(room.code, round.id, quizReview === 'ready' ? 'visible' : 'dismissed'))}>
                {quizReview === 'ready' ? 'Mostrar tabela do quiz' : 'Fechar tabela e continuar'}
              </button>
            </>
          ) : choosingExtras ? (
            <>
              <p>Aguardando {players.find((player) => player.id === giftState.bonus_choice?.player_id)?.name} escolher um presente extra no celular.</p>
              <details className="gift-controls__emergency">
                <summary>Emergência: jogador sem celular</summary>
                <p>Se a recuperação da sessão falhou, sorteie um Gift disponível para este jogador.</p>
                <button type="button" disabled={busy} onClick={() => {
                  const choice = giftState.bonus_choice
                  if (!choice || !window.confirm('Sortear um presente extra aleatoriamente para o jogador da vez?')) return
                  void runAction(() => drawBonusGiftEmergency(room.code, choice.player_id, choice.available.length))
                }}>Sortear Gift de emergência</button>
              </details>
            </>
          ) : isActiveReward(reward) ? (
            <>
              <strong>{winner?.name} · {rewards[reward.reward_type].title}</strong>
              <p>{reward.result ?? 'Aguardando a escolha do vencedor pelo celular.'}</p>
              <button type="button" disabled={busy} onClick={() => void runAction(() => resolveReward(room.code, reward.id, 'cancel'))}>
                Cancelar missão
              </button>
            </>
          ) : round?.status === 'roulette' ? (
            <>
              <p>{getRouletteFrame(round, now).phase === 'rejected' ? 'Já jogado. Girando novamente…' : now < Date.parse(round.reveal_at) ? 'Girando a roleta…' : miniGames[round.game_key]}</p>
              {round.game_key === 'santa_says' && <button type="button" className="button--secondary" disabled={busy || now < Date.parse(round.reveal_at)} onClick={() => void runAction(() => startSantaPractice(room.code, round.id))}>Treinar (sem pontos)</button>}
              <button type="button" disabled={busy || now < Date.parse(round.reveal_at)} onClick={() => void runAction(() => startGameRound(room.code, round.id))}>
                Iniciar minigame
              </button>
            </>
          ) : round?.status === 'playing' ? (
            <>
            <p role="status">
              {miniGames[round.game_key]}
              {gameState.memory ? ` · Nível ${gameState.memory.level}` : ''}
              {round.game_key === 'christmas_quiz' && gameState.quiz
                ? ` · Pergunta ${gameState.quiz.number}/${gameState.quiz.total} · ${gameState.quiz.submitted_count}/${gameState.participant_count} responderam`
                : round.game_key === 'santa_says' && gameState.santa
                ? gameState.santa.number === 0 ? " · Treino (sem pontos)" : ` · Comando ${gameState.santa.number} · ${gameState.santa.active_count} jogadores restantes`
                : round.game_key === 'pass_the_bomb' && gameState.bomb
                ? ` · ${gameState.bomb.active_player_ids.length} jogadores restantes`
                : round.game_key === 'gift_catch' && gameState.gift_catch?.survival
                ? ` · ${gameState.gift_catch.active_count} jogadores restantes`
                : `${round.game_key !== 'gift_catch' ? ` · ${gameState.submitted_count}/${gameState.participant_count} enviaram` : ''} · ${secondsUntil(round.ends_at, now)}s`}
            </p>
            {round.game_key === 'gift_catch' && gameState.gift_catch?.survival && <details className="gift-controls__emergency">
              <summary>Emergência: coleta travada</summary>
              <p>Encerra a coleta e o servidor apura os pontos já registrados.</p>
              <button type="button" disabled={busy || secondsUntil(round.starts_at, now) > 0} onClick={() => {
                if (window.confirm('Encerrar Gift Catch e apurar os pontos atuais?')) void runAction(() => finishGiftCatchEmergency(room.code, round.id))
              }}>Encerrar e apurar pontos</button>
            </details>}
            </>
          ) : (
            <>
              {reward?.result && <p>{reward.result}</p>}
              {hasAvailableGame && hasRoundsLeft ? (
                <button type="button" disabled={busy || (bonus ? finalists.length < 2 : giftOwners.length < 2)} onClick={() => void runAction(spin)}>
                  Girar a roleta
                </button>
              ) : bonus ? (
                <button type="button" disabled={busy} onClick={() => void runAction(() => finishFinale(room.code))}>Abrir escolha dos extras</button>
              ) : (
                <button type="button" disabled={busy || !giftState.return_player_ids} onClick={() => void runAction(() => startFinale(room.code))}>Iniciar grande final</button>
              )}
            </>
          )}
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
