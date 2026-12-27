import { useState } from 'react'
import { resolveReward, rewards } from '../../lib/gifts'
import type { Gift, GiftReward, RewardAction } from '../../lib/gifts'
import type { Player } from '../../lib/rooms'
import { errorMessage } from '../../lib/supabase'

type RewardChoiceProps = {
  code: string
  reward: GiftReward
  players: Player[]
  gifts: Gift[]
  onUpdated: () => Promise<void>
}

export function RewardChoice({ code, reward, players, gifts, onUpdated }: RewardChoiceProps) {
  const [targetId, setTargetId] = useState('')
  const [secondTargetId, setSecondTargetId] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const definition = rewards[reward.reward_type]
  const isDouble = reward.reward_type === 'double_trouble'
  const needsTarget = ['gift_swap', 'santas_peek', 'steal_reveal', 'double_trouble'].includes(reward.reward_type)
  const targets = players.filter((player) =>
    player.id !== reward.winner_player_id && gifts.some((gift) => gift.owner_player_id === player.id),
  )

  const ownGift = gifts.find((gift) => gift.owner_player_id === reward.winner_player_id)
  const selectedTarget = targets.find((player) => player.id === targetId)
  const secondTarget = targets.find((player) => player.id === secondTargetId)
  const revealedTarget = targets.find((player) => player.id === reward.target_player_id)
  const targetGift = gifts.find((gift) => gift.owner_player_id === targetId)
  const secondGift = gifts.find((gift) => gift.owner_player_id === secondTargetId)

  const actionLabels = {
    secret: 'Continuar',
    gift_swap: 'Confirmar troca',
    santas_peek: 'Escolher este Gift para espiar',
    steal_reveal: 'Escolher este Gift para espiar',
    double_trouble: 'Confirmar troca entre os dois',
    christmas_shield: 'Ativar meu escudo',
    christmas_chaos: 'Ativar troca surpresa',
  } as const

  function targetLabel(player: Player) {
    const gift = gifts.find((item) => item.owner_player_id === player.id)
    return `${player.name} · Gift ${gift?.number}`
  }

  async function choose(action: RewardAction) {
    if (busy) return
    setBusy(true)
    setError('')
    try {
      await resolveReward(code, reward.id, action, targetId || undefined, secondTargetId || undefined)
      await onUpdated()
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  return (
    <section className="reward-choice" aria-labelledby="reward-choice-title">
      <p className="reward-choice__eyebrow">Você ganhou uma missão!</p>
      <h2 id="reward-choice-title">{definition.title}</h2>
      {ownGift && <p>Seu presente atual: <strong>Gift {ownGift.number}</strong></p>}
      <p>{definition.description}</p>
      {reward.reward_type === 'christmas_shield' && <p>O escudo é secreto. Você decide se conta aos outros ou guarda a surpresa.</p>}
      {reward.status === 'revealed' ? (
        <>
          <p className="reward-choice__confirmation">
            Peça ao host para ver, em segredo, o Gift {reward.target_gift_number}{revealedTarget ? ` de ${revealedTarget.name}` : ''}.
            {reward.reward_type === 'steal_reveal'
              ? ' Depois de espiar, decida se quer trocar o seu presente por esse.'
              : ' Quando terminar, confirme abaixo. Os Gifts permanecem com seus donos.'}
          </p>
          {reward.reward_type === 'steal_reveal' ? (
            <>
              <button className="button" type="button" disabled={busy} onClick={() => void choose('swap')}>Trocar meu Gift por este</button>
              <button className="button button--secondary" type="button" disabled={busy} onClick={() => void choose('keep')}>Manter meu presente</button>
            </>
          ) : (
            <button className="button" type="button" disabled={busy} onClick={() => void choose('finish')}>Terminei de espiar · continuar</button>
          )}
        </>
      ) : (
        <>
          {needsTarget && (
            <label className="player-profile__field">
              {isDouble ? '1. Escolha o primeiro jogador' : '1. Escolha o jogador e o Gift'}
              <select value={targetId} disabled={busy} onChange={(event) => {
                setTargetId(event.target.value)
                if (secondTargetId === event.target.value) setSecondTargetId('')
              }}>
                <option value="">Selecione um jogador</option>
                {targets.map((player) => <option key={player.id} value={player.id}>{targetLabel(player)}</option>)}
              </select>
            </label>
          )}
          {isDouble && (
            <label className="player-profile__field">
              2. Escolha quem vai trocar com ele
              <select value={secondTargetId} disabled={busy || !targetId} onChange={(event) => setSecondTargetId(event.target.value)}>
                <option value="">Selecione outro jogador</option>
                {targets.filter((player) => player.id !== targetId).map((player) => <option key={player.id} value={player.id}>{targetLabel(player)}</option>)}
              </select>
            </label>
          )}
          {reward.reward_type === 'gift_swap' && selectedTarget && targetGift && ownGift &&
            <p className="reward-choice__confirmation">Você recebe o Gift {targetGift.number} de {selectedTarget.name}. {selectedTarget.name} recebe seu Gift {ownGift.number}.</p>}
          {isDouble && selectedTarget && secondTarget && targetGift && secondGift &&
            <p className="reward-choice__confirmation">{selectedTarget.name} recebe Gift {secondGift.number}; {secondTarget.name} recebe Gift {targetGift.number}. Seu Gift permanece com você.</p>}
          {(reward.reward_type === 'gift_swap' || isDouble) && <p className="panel__note">Se houver um Shield, a troca poderá ser bloqueada.</p>}
          <button className="button" type="button" disabled={busy || (needsTarget && !targetId) || (isDouble && !secondTargetId)} onClick={() => void choose(needsTarget ? 'select' : 'accept')}>
            {busy ? 'Confirmando…' : actionLabels[reward.reward_type]}
          </button>
          <button className="button button--secondary" type="button" disabled={busy} onClick={() => void choose('keep')}>Não usar missão · continuar</button>
        </>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
