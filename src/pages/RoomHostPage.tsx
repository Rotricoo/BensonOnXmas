import { useRef, useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import { PresentationContent } from '../components/presentation/PresentationContent'
import { HostHistory } from '../components/host/HostHistory'
import { PlayerRecovery } from '../components/host/PlayerRecovery'
import { GiftHostControls } from '../components/host/GiftHostControls'
import { useRoom } from '../hooks/useRoom'
import { useGameClock } from '../hooks/useGameClock'
import { resetRoomCompletely, resetRoomGame, setRoomStage, stages } from '../lib/rooms'
import type { Stage } from '../lib/rooms'
import { errorMessage } from '../lib/supabase'

const stageLabels: Record<Stage, string> = {
  attention: '1. Atenção',
  warning: '2. Christmas emergency',
  lounge: '3. Lounge',
}

export function RoomHostPage() {
  const { code = '' } = useParams()
  const { state, connection, error, updateRoom, refreshRoom } = useRoom(code, 'dashboard')
  const now = useGameClock(state?.gameState)
  const [busy, setBusy] = useState(false)
  const [controlError, setControlError] = useState('')
  const resetDialog = useRef<HTMLDialogElement>(null)
  const [resetError, setResetError] = useState('')
  const [resetComplete, setResetComplete] = useState(false)

  async function changeStage(stage: Stage) {
    if (busy) return
    setBusy(true)
    setControlError('')
    try {
      updateRoom(await setRoomStage(code, stage))
    } catch (cause) {
      setControlError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  async function confirmReset() {
    if (busy) return
    setBusy(true)
    setResetError('')
    setControlError('')
    try {
      updateRoom(await (resetComplete ? resetRoomCompletely(code) : resetRoomGame(code)))
      await refreshRoom()
      resetDialog.current?.close()
    } catch (cause) {
      setResetError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  if (!state || !state.isHost) {
    return <main className="panel"><h1>{state ? 'Área exclusiva do host' : 'Abrindo dashboard…'}</h1>{error && <p role="alert">{error}</p>}<Link to="/host">Voltar</Link></main>
  }

  const { room, players, giftState, gameState } = state

  return (
    <main className="panel host-dashboard">
      <Link className="panel__back" to="/host">← Minhas salas</Link>
      <p className="panel__eyebrow">Host dashboard · {room.code}</p>
      <h1>{room.name}</h1>
      <p>Sala com {players.length}/{room.player_limit} jogadores · {connection === 'connected' ? `Conectada · Resposta do servidor: ${state.latencyMs} ms` : 'Reconectando…'}</p>
      <div className="host-dashboard__layout">
        <section className="host-dashboard__monitor" aria-label="Monitor da apresentação">
          <div className="host-dashboard__monitor-header">
            <h2>Ao vivo na TV</h2>
            <span className="host-dashboard__live">{connection === 'connected' ? '● LIVE' : 'Reconectando…'}</span>
          </div>
          <div className={`show show--${room.stage} show--embedded`}>
            <PresentationContent stage={room.stage} room={room} players={players} giftState={giftState} gameState={gameState} now={now} />
          </div>
          <a className="button" href={`/room/${room.code}`} target="_blank" rel="noreferrer">Abrir tela da TV ↗</a>
          <p className="panel__note">Compartilhe apenas a janela da TV. Pressione M na janela da TV para ativar ou silenciar a música e os efeitos sonoros.</p>
        </section>
        <div className="host-dashboard__actions">
          <section className="panel__section">
            <h2>Apresentação</h2>
            <div className="panel__actions">
              {stages.map((stage) => <button className={`button${room.stage === stage ? '' : ' button--secondary'}`} disabled={busy || room.stage === stage || (Boolean(giftState.drawn_at) && stage !== 'lounge') || Boolean(room.finale_status)} type="button" key={stage} onClick={() => void changeStage(stage)}>{stageLabels[stage]}</button>)}
            </div>
          </section>
          {room.stage === 'lounge' && (
            <section className="panel__section">
              <GiftHostControls room={room} players={players} giftState={giftState} gameState={gameState} now={now} onUpdated={refreshRoom} />
            </section>
          )}
          <HostHistory gameState={gameState} giftState={giftState} players={players} />
        </div>
      </div>
      <div className="host-dashboard__utilities">
        <details className="host-dashboard__utility"><summary>Recuperar jogador</summary><PlayerRecovery code={room.code} players={players} /></details>
        <details className="host-dashboard__utility"><summary>Reiniciar partida</summary>
        <div className="panel__actions">
        <button className="button button--danger" type="button" disabled={busy} onClick={() => {
          setResetError('')
          setResetComplete(false)
          resetDialog.current?.showModal()
        }}>
          Reset Game
        </button>
        <button className="button button--secondary host-dashboard__reset-all" type="button" disabled={busy} onClick={() => {
          setResetError('')
          setResetComplete(true)
          resetDialog.current?.showModal()
        }}>Reset completo</button>
        </div>
        </details>
      </div>
      <dialog
        className="host-dashboard__reset-dialog"
        ref={resetDialog}
        aria-labelledby="reset-title"
        aria-describedby="reset-description"
        onCancel={(event) => { if (busy) event.preventDefault() }}
      >
        <h2 id="reset-title">{resetComplete ? 'Apagar a partida e todos os jogadores?' : 'Reiniciar o jogo?'}</h2>
        <p id="reset-description">O sorteio, as estrelas, as missões e os resultados serão apagados. A apresentação voltará ao início.</p>
        <p>{resetComplete ? 'Todos os jogadores e suas selfies serão removidos. Eles terão de escanear o QR Code e entrar novamente. A configuração da sala e a selfie do host serão mantidas.' : 'Os jogadores, selfies, QR Code e configurações da sala serão mantidos.'}</p>
        {resetError && <p className="form-error" role="alert">{resetError}</p>}
        <div className="panel__actions">
          <button className="button button--secondary" type="button" disabled={busy} onClick={() => resetDialog.current?.close()}>Cancelar</button>
          <button className="button button--danger" type="button" disabled={busy} onClick={() => void confirmReset()}>{busy ? 'Reiniciando…' : 'Sim, reiniciar'}</button>
        </div>
      </dialog>
      {(error || controlError) && <p className="form-error" role="alert">{controlError || error}</p>}
    </main>
  )
}
