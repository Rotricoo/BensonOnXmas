import { QRCodeSVG } from 'qrcode.react'
import { BonusIntro } from '../finale/BonusIntro'
import { SpecialGiftNotice } from '../finale/SpecialGiftNotice'
import { FinaleShow } from '../finale/FinaleShow'
import { LoungeLights } from './LoungeLights'
import { Character } from '../characters/Character'
import { GiftPile } from './GiftPile'
import { GameShow } from '../games/GameShow'
import { getPlayerCharacter, hostCharacter } from '../../data/characters'
import type { Player, Room } from '../../lib/rooms'
import { isActiveReward, rewards } from '../../lib/gifts'
import type { GiftState } from '../../lib/gifts'
import type { GameState } from '../../lib/games'
import lounge from '../../assets/characters/lounge.png'

type LoungeProps = {
  room?: Room
  players: Player[]
  giftState?: GiftState
  gameState?: GameState
  now: number
}

export function Lounge({ room, players, giftState, gameState, now }: LoungeProps) {
  const drawn = Boolean(giftState?.drawn_at)
  const bonus = room?.finale_status === 'bonus'
  const finalists = giftState?.bonus_finalists ?? []
  const bonusPlayers = players.filter((player) => finalists.some((finalist) => finalist.player_id === player.id))
  const bonusStarted = gameState?.round?.phase === 2
  const reward = giftState?.latest_reward ?? null
  const secretReward = reward?.reward_type === 'christmas_shield' || reward?.reward_type === 'secret'
  const winner = players.find((player) => player.id === reward?.winner_player_id)
  const publicGameUrl = import.meta.env.VITE_PUBLIC_GAME_URL || window.location.origin
  const invitationUrl = room && !drawn ? new URL(`/join/${room.code}`, publicGameUrl) : null
  const phoneReady = invitationUrl?.protocol === 'https:' &&
    !['localhost', '127.0.0.1', '[::1]'].includes(invitationUrl.hostname)

  return (
    <section className="lounge" aria-label="Christmas Lounge">
      <img className="lounge__background" src={lounge} alt="Sala decorada de Natal" />
      <LoungeLights />
      <GiftPile count={room?.gift_count ?? 8} />
      <div className="lounge__television">
        {bonus ? (
          <>
            <h1>Disputa dos extras!</h1>
            <p>{finalists.length} finalistas · {giftState?.gifts.filter((gift) => gift.owner_player_id === null).length} presentes</p>
          </>
        ) : room?.demo_mode && !gameState?.round ? (
          <>
            <h1>Ready to play?</h1>
            <p>Gire a roleta e recupere os presentes!</p>
          </>
        ) : drawn ? (
          <>
            <h1>{secretReward ? 'Missão secreta' : reward ? rewards[reward.reward_type].title : 'Presentes recuperados!'}</h1>
            <p>{secretReward ? (isActiveReward(reward) ? `${winner?.name} recebeu uma missão privada.` : 'Missão secreta concluída.') : reward?.result ?? (isActiveReward(reward) ? `${winner?.name} está escolhendo…` : 'Veja seu número de presente no celular.')}</p>
          </>
        ) : (
          <>
            <h1>Querem os presentes de volta?</h1>
            <p>{room ? `${players.length} / ${room.player_limit} jogadores` : 'Christmas Lounge'}</p>
            {room && <p>Escaneiem o QR Code para entrar no caos.</p>}
          </>
        )}
      </div>
      <div className="lounge__frame">
        {invitationUrl ? (
          <a href={invitationUrl.href} target="_blank" rel="noreferrer" aria-label="Abrir convite">
            <QRCodeSVG value={invitationUrl.href} level="M" marginSize={2} title="Escaneie para entrar no jogo" />
          </a>
        ) : <span>{room?.demo_mode ? "Solo Demo" : drawn ? "Jogo em andamento" : "QR code"}</span>}
      </div>
      <div className="lounge__players">
        <div className="lounge__player lounge__player--host">
          <Character character={hostCharacter} photo={room?.host_photo ?? ''} illustrated={room?.demo_mode} />
          <span>Host</span>
        </div>
        {players.map((player) => {
          const gift = giftState?.gifts.find((item) => item.owner_player_id === player.id)
          const wins = gameState?.wins[player.id] ?? 0
          const bonusWins = gameState?.bonus_wins?.[player.id] ?? 0

          return (
            <div className="lounge__player" key={player.id}>
              <Character character={getPlayerCharacter(player.character_id)} photo={player.photo} illustrated={player.illustrated_avatar} />
              <span>
                {player.name}
                {wins > 0 && <b className="lounge__stars" aria-label={`${wins} vitórias`}> {'★'.repeat(wins)}</b>}
              </span>
              {bonusWins > 0 && <span className="lounge__bonus-stars" aria-label={`${bonusWins} vitórias na disputa extra`}>+ {'★'.repeat(bonusWins)}</span>}
              {gift && <span className="lounge__gift">Gift {gift.number}</span>}
            </div>
          )
        })}
      </div>
      {giftState?.bonus_choice ? <section className="game-show game-show--result">
        {bonus && !bonusStarted && gameState && <SpecialGiftNotice players={players} gameState={gameState} giftState={giftState} />}
        <p>Disputa dos extras · escolha por ranking</p>
        <h2>{players.find((player) => player.id === giftState.bonus_choice?.player_id)?.name}, escolha seu Gift!</h2>
        <p>Disponíveis: {giftState.bonus_choice.available.map((number) => `Gift ${number}`).join(' · ')}</p>
      </section> : room?.finale_status === 'completed' && gameState && giftState
        ? <FinaleShow players={players} gameState={gameState} giftState={giftState} />
        : bonus && !bonusStarted
          ? gameState && giftState && <BonusIntro players={players} gameState={gameState} giftState={giftState} />
          : drawn && gameState && !gameState.round && !room?.demo_mode
            ? <section className="game-show"><p className="game-show__eyebrow">Let's play!</p><h2>Recuperem seus presentes!</h2><p>Vocês receberam um Gift provisório. Disputem os seis minigames, ganhem estrelas e recebam missões que podem mudar os presentes de mão.</p><p>Olhem para a TV e sigam as instruções no celular. Se sobrarem presentes, os melhores colocados disputarão os extras no final.</p></section>
            : gameState && <GameShow gameState={gameState} players={bonus ? bonusPlayers : players} now={now} />}
      {invitationUrl && !phoneReady && <p className="lounge__notice">Link local de teste. Use o endereço oficial HTTPS nos celulares.</p>}
    </section>
  )
}
