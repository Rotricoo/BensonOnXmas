import type { GameState } from '../../lib/games'
import type { GiftState } from '../../lib/gifts'
import type { Player } from '../../lib/rooms'

const nameList = new Intl.ListFormat('pt-BR', { type: 'conjunction' })

type SpecialGiftNoticeProps = {
  players: Player[]
  gameState: GameState
  giftState: GiftState
}

export function SpecialGiftNotice({ players, gameState, giftState }: SpecialGiftNoticeProps) {
  const returnIds = giftState.return_player_ids ?? []
  const guests = players.filter((player) => returnIds.includes(player.id))
  if (guests.length === 0) return null

  const highest = Math.max(0, ...players.map((player) => gameState.wins[player.id] ?? 0))
  const leaders = guests.filter((player) => highest > 0 && gameState.wins[player.id] === highest)
  const names = nameList.format(guests.map((player) => player.name))
  const leaderNames = nameList.format(leaders.map((player) => player.name))
  const multiple = guests.length > 1
  let message = multiple
    ? 'A bichona verde lembrou de vocês. Até ela sabe que guardar presente bom é um talento.'
    : 'A bichona verde lembrou de você. Até ela sabe que guardar presente bom é um talento.'
  if (leaders.length === guests.length) {
    message = multiple
      ? 'Vocês terminaram no topo do ranking! A bichona verde teve que caprichar na surpresa.'
      : 'Você terminou no topo do ranking! A bichona verde teve que caprichar na surpresa.'
  } else if (leaders.length > 0) {
    message = leaders.length === 1
      ? `${leaderNames} terminou no topo! A bichona verde viu tudo e preparou uma surpresa pra vocês.`
      : `${leaderNames} terminaram no topo! A bichona verde viu tudo e preparou uma surpresa pra vocês.`
  }

  return (
    <div className="special-gift">
      <p className="special-gift__headline"><strong>{names}, atenção!</strong></p>
      <p>{message}</p>
      <p>{multiple
        ? 'Os Gifts de vocês voltam pra disputa. Aguardem: já já tem um presente especial pra cada um!'
        : 'Seu Gift volta pra disputa. Aguarde: já já tem um presente especial pra você!'}</p>
    </div>
  )
}
