import { useState } from 'react'
import { Character } from '../characters/Character'
import { GamePlayer } from '../games/GamePlayer'
import { RewardChoice } from './RewardChoice'
import { getPlayerCharacter } from '../../data/characters'
import { useRoom } from '../../hooks/useRoom'
import type { RoomState } from '../../hooks/useRoom'
import { useGameClock } from '../../hooks/useGameClock'
import { chooseBonusGift, isActiveReward, rewards } from '../../lib/gifts'
import { errorMessage } from '../../lib/supabase'
import type { Player } from '../../lib/rooms'

type PlayerControllerProps = {
  code: string
  player: Player
}

export function PlayerController({ code, player }: PlayerControllerProps) {
  const { state, error, refreshRoom } = useRoom(code)
  return <main><PlayerControllerContent code={code} player={player} state={state} error={error} refreshRoom={refreshRoom} /></main>
}

type PlayerControllerContentProps = PlayerControllerProps & {
  state?: RoomState
  error: string
  refreshRoom: () => Promise<void>
}

export function PlayerControllerContent({ code, player, state, error, refreshRoom }: PlayerControllerContentProps) {
  const [choosing, setChoosing] = useState(false)
  const [choiceError, setChoiceError] = useState('')
  const gift = state?.giftState.gifts.find((item) => item.owner_player_id === player.id)
  const reward = state?.giftState.latest_reward ?? null
  const winner = state?.players.find((item) => item.id === reward?.winner_player_id)
  const giftState = state?.giftState
  const gameState = state?.gameState
  const round = gameState?.round
  const finaleStatus = state?.room.finale_status
  const bonus = finaleStatus === 'bonus'
  const finalist = giftState?.bonus_finalists?.some((entry) => entry.player_id === player.id)
  const bonusGifts = giftState?.bonus_gifts?.filter((item) => item.owner_player_id === player.id) ?? []
  const bonusChoice = giftState?.bonus_choice
  const activeGame = Boolean(round && round.status !== 'completed')
  const wins = gameState?.wins[player.id] ?? 0
  const now = useGameClock(gameState)

  async function chooseExtra(number: number) {
    if (choosing) return
    setChoosing(true)
    setChoiceError('')
    try {
      await chooseBonusGift(code, number)
      await refreshRoom()
    } catch (cause) {
      setChoiceError(errorMessage(cause))
    } finally {
      setChoosing(false)
    }
  }

  return (
    <div className="panel panel--player player-controller">
      <header className="player-controller__identity">
        <Character character={getPlayerCharacter(player.character_id)} photo={player.photo} illustrated={player.illustrated_avatar} />
        <div><h1>{player.name} {wins > 0 && <span className="player-stars" aria-label={`${wins} vitórias`}>{'★'.repeat(wins)}</span>}</h1>
          {gift && <p>Gift {gift.number}{gift.shielded ? ' · Shield' : ''}</p>}
        </div>
      </header>
      {finaleStatus === 'completed' && (
        <section className="game-player game-player--result">
          <h2>Vocês salvaram o Natal! 🎄</h2>
          <p>{gift ? `Seu presente: Gift ${gift.number}` : 'O host entregará seu presente.'}</p>
          {bonusGifts.length > 0 && <p>Extras: {bonusGifts.map((item) => `Gift ${item.number}`).join(', ')}</p>}
          <p>{wins} ★{!state?.room.demo_mode && <> · {gameState?.bonus_wins?.[player.id] ?? 0} vitórias na disputa extra</>}</p>
        </section>
      )}
      {bonusChoice && <section className="game-player">
        <h2>Escolha dos extras 🎁</h2>
        {bonusChoice.player_id === player.id ? <>
          <p>É a sua vez! Escolha o Gift que você quer levar.</p>
          <div className="panel__actions">{bonusChoice.available.map((number) => <button className="button" key={number} disabled={choosing} onClick={() => void chooseExtra(number)}>Gift {number}</button>)}</div>
        </> : <p>{state?.players.find((item) => item.id === bonusChoice.player_id)?.name} está escolhendo. Acompanhe na TV.</p>}
        {bonusGifts.length > 0 && <p>Seus extras: {bonusGifts.map((item) => `Gift ${item.number}`).join(', ')}</p>}
        {choiceError && <p className="form-error" role="alert">{choiceError}</p>}
      </section>}
      {bonus && !bonusChoice && (
        <section className="player-gift">
          <p>{finalist ? 'Você se classificou para a disputa dos extras!' : gift ? 'Seu Gift está garantido. Acompanhe a disputa dos extras na TV!' : 'Seu Gift retornou à disputa. O host entregará seu presente reservado.'}</p>
          {round?.phase !== 2 && <p>{giftState?.gifts.filter((item) => !item.owner_player_id).length ?? 0} Gifts restantes · {giftState?.bonus_finalists?.length ?? 0} finalistas. Seis novos desafios. As estrelas desta rodada valem para os Gifts extras.</p>}
          {finalist && <strong>{gameState?.bonus_wins?.[player.id] ?? 0} ★</strong>}
        </section>
      )}
      {!bonusChoice && finaleStatus !== 'completed' && (!bonus || (finalist && round?.phase === 2)) && state && gameState && round && (
        <GamePlayer key={round.id} gameState={gameState} player={player} players={state.players} now={now} onUpdated={refreshRoom} />
      )}
      {!activeGame && !finaleStatus && (
        <>
          {!gift && (
            <p className="player-controller__status" role="status">{giftState?.drawn_at ? 'Atualizando seu presente…' : 'Encontre seu personagem na TV e aguarde o sorteio.'}</p>
          )}
          {gift && (
            <section className="player-gift" aria-label="Seu presente atual">
              <p>Seu presente</p>
              <strong>Gift {gift.number}</strong>
              {gift.shielded && <p>Protegido por Christmas Shield</p>}
              <p>{state?.room.demo_mode ? "Vença o minigame para ganhar uma estrela e a chance de trocar seu Gift virtual." : "Este é seu Gift provisório. Vença minigames para ganhar estrelas e missões de presente; siga as instruções na TV."}</p>
            </section>
          )}
          {isActiveReward(reward) && state && (
            reward.winner_player_id === player.id ? (
              <RewardChoice
                key={reward.id}
                code={code}
                reward={reward}
                players={state.players}
                gifts={state.giftState.gifts}
                onUpdated={refreshRoom}
              />
            ) : (
              <section className="reward-choice">
                <h2>{winner?.name} ganhou {rewards[reward.reward_type].title}</h2>
                <p>{reward.result ?? 'Aguardando a decisão.'}</p>
              </section>
            )
          )}
          {!isActiveReward(reward) && reward?.result && <p className="player-gift__result" role="status">{reward.result}</p>}

        </>
      )}
      {error && (
        <section className="game-player">
          <p role="alert">{error}</p>
          <button className="button" type="button" onClick={() => window.location.reload()}>Reconectar</button>
          {!state?.room.demo_mode && <p>Se perdeu sua sessão, peça ao host um link de recuperação.</p>}
        </section>
      )}
    </div>
  )
}
