import { SpecialGiftNotice } from './SpecialGiftNotice'
import type { GameState } from '../../lib/games'
import type { GiftState } from '../../lib/gifts'
import type { Player } from '../../lib/rooms'

type BonusIntroProps = {
  players: Player[]
  gameState: GameState
  giftState: GiftState
}

export function BonusIntro({ players, gameState, giftState }: BonusIntroProps) {
  const extras = giftState.gifts.filter((gift) => gift.owner_player_id === null).length
  const finalists = players.filter((player) => giftState.bonus_finalists?.some((finalist) => finalist.player_id === player.id))
    .sort((first, second) => (gameState.wins[second.id] ?? 0) - (gameState.wins[first.id] ?? 0))

  const extraSeat = extras === 2 && finalists.length === 3 &&
    (gameState.wins[finalists[1].id] ?? 0) > (gameState.wins[finalists[2].id] ?? 0)
  const prizePlaces = extras === 1 ? 'Somente o primeiro colocado' : `Somente os ${extras} primeiros colocados`

  return (
    <section className="game-show bonus-intro" aria-label="Explicação da disputa dos extras">
      <p className="game-show__eyebrow">The Christmas Finale</p>
      <SpecialGiftNotice players={players} gameState={gameState} giftState={giftState} />
      <h2>{extras} {extras === 1 ? 'presente extra' : 'presentes extras'} para conquistar! 🎁</h2>
      <p>{finalists.length} finalistas · {extraSeat ? `vaga surpresa para ${finalists[2].name}!` : 'classificação por estrelas, incluindo empates'}</p>
      <div className="finale__finalists">
        {finalists.map((player) => <span key={player.id}>{player.name} · {gameState.wins[player.id] ?? 0} ★</span>)}
      </div>
      <p>Seis minigames mais difíceis. As estrelas desta rodada definem o ranking. {finalists.length > extras ? `${prizePlaces} ${extras === 1 ? 'escolhe' : 'escolhem'} um Gift extra no celular.` : 'Os mais bem colocados escolhem primeiro pelo celular.'}</p>
      <p><strong>Que vença o melhor!</strong></p>
    </section>
  )
}
