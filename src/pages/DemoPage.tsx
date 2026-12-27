import { useState } from 'react'
import { Link, Navigate, useParams } from 'react-router-dom'
import { PresentationContent } from '../components/presentation/PresentationContent'
import { PlayerControllerContent } from '../components/player/PlayerController'
import { useGameClock } from '../hooks/useGameClock'
import { useRoom } from '../hooks/useRoom'
import { spinDemoRoulette } from '../lib/demo'
import { startGameRound } from '../lib/games'
import { isActiveReward, startFinale } from '../lib/gifts'
import { errorMessage } from '../lib/supabase'

export function DemoPage() {
  const { code = '' } = useParams()
  const { state, error, refreshRoom, connection } = useRoom(code, 'dashboard')
  const [busy, setBusy] = useState(false)
  const [actionError, setActionError] = useState('')
  const now = useGameClock(state?.gameState)

  async function run(action: () => Promise<void>) {
    if (busy) return
    setBusy(true)
    setActionError('')
    try {
      await action()
      await refreshRoom()
    } catch (cause) {
      setActionError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  if (!state) return (
    <main className="panel">
      <Link to="/">← Home</Link>
      <h1>{error ? 'Não foi possível abrir a demo' : 'Preparando o Natal…'}</h1>
      {error && <p role="alert">{error}</p>}
    </main>
  )
  if (!state.room.demo_mode || !state.isHost) return <Navigate to="/" replace />
  const { room, players, gameState, giftState } = state
  const player = players.find((item) => !item.is_bot)
  const round = gameState.round
  const reward = giftState.latest_reward
  const completed = room.finale_status === 'completed'
  const canStart = round?.status === 'roulette' && now >= Date.parse(round.reveal_at)
  const guesses = round?.result && 'entries' in round.result && 'secret_number' in round.result ? round.result.entries : []
  const canFinish = round?.status === 'completed' && !isActiveReward(reward)

  return (
    <main className="demo-page">
      <header className="demo-page__header">
        <div>
          <Link to="/" className="demo-page__back">← Benson ON Xmas</Link>
          <h1>Solo Demo</h1>
          <p>1 jogador · {players.length - 1} {players.length === 2 ? 'bot' : 'bots'} · 1 minigame · Gifts virtuais</p>
          <p className="demo-page__instructions" lang="en">Spin the wheel, guess a number from 1 to 100 and win the chance to swap gifts.</p>
        </div>
        <span className="demo-page__connection" role="status">{connection === 'connected' ? '● Conectado ao Supabase' : 'Reconectando…'}</span>
      </header>

      <div className="demo-page__layout">
        <section className="demo-page__tv" aria-labelledby="demo-tv-heading">
          <h2 id="demo-tv-heading">📺 TV compartilhada</h2>
          <div className="show show--lounge show--embedded">
            <PresentationContent stage="lounge" room={room} players={players} giftState={giftState} gameState={gameState} now={now} />
          </div>
          <div className="demo-page__controls">
            {!round && <button className="button" disabled={busy} onClick={() => void run(() => spinDemoRoulette(code))}>Spin the wheel 🎡</button>}
            {round?.status === 'roulette' && <button className="button" disabled={busy || !canStart} onClick={() => void run(() => startGameRound(code, round.id))}>{canStart ? 'Start minigame' : 'Girando a roleta…'}</button>}
            {round?.status === 'playing' && <p role="status">Use o controle do jogador para enviar seu palpite.</p>}
            {round?.status === 'completed' && isActiveReward(reward) && <p role="status">O vencedor decide se deseja trocar seu Gift.</p>}
            {canFinish && !completed && <button className="button" disabled={busy} onClick={() => void run(() => startFinale(code))}>Final ranking 🏆</button>}
            {completed && <Link className="button" to="/demo">Play again</Link>}
            {actionError && <p className="form-error" role="alert">{actionError}</p>}
          </div>
        </section>

        <section className="demo-page__phone" aria-labelledby="demo-phone-heading">
          <h2 id="demo-phone-heading">📱 Seu controle</h2>
          {player && <PlayerControllerContent key={room.id} code={code} player={player} state={state} error={error} refreshRoom={refreshRoom} />}
          {guesses.length > 0 && !completed && (
            <section className="demo-page__guesses" aria-label="Resultado dos palpites">
              <h3>Palpites · Guesses</h3>
              <table>
                <thead><tr><th scope="col">Jogador</th><th scope="col">Palpite</th><th scope="col">Distância</th></tr></thead>
                <tbody>{guesses.map((entry) => <tr key={entry.player_id}>
                  <th scope="row">{players.find((item) => item.id === entry.player_id)?.name}</th>
                  <td>{entry.guess}</td>
                  <td>{entry.distance}</td>
                </tr>)}</tbody>
              </table>
            </section>
          )}
        </section>
      </div>
      <p className="demo-page__note">Os bots enviam palpites automaticamente. O Supabase calcula o vencedor e controla os Gifts usando as mesmas regras do jogo multiplayer.</p>
    </main>
  )
}
