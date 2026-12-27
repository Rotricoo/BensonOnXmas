import { useState } from 'react'
import { QRCodeSVG } from 'qrcode.react'
import { issuePlayerRecovery } from '../../lib/rooms'
import type { Player } from '../../lib/rooms'
import { errorMessage } from '../../lib/supabase'

type PlayerRecoveryProps = {
  code: string
  players: Player[]
}

export function PlayerRecovery({ code, players }: PlayerRecoveryProps) {
  const [selected, setSelected] = useState('')
  const [link, setLink] = useState('')
  const [busy, setBusy] = useState(false)
  const [copied, setCopied] = useState(false)
  const [error, setError] = useState('')

  async function generate() {
    if (!selected || busy) return
    setBusy(true)
    setError('')
    setLink('')
    setCopied(false)
    try {
      const token = await issuePlayerRecovery(code, selected)
      const publicUrl = import.meta.env.VITE_PUBLIC_GAME_URL || window.location.origin
      setLink(new URL(`/recover/${code}/${token}`, publicUrl).href)
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(link)
      setCopied(true)
    } catch {
      setError('Copie o endereço exibido manualmente.')
    }
  }

  if (!players.length) return null

  return (
    <section className="panel__section player-recovery">
      <p>Perdeu a sessão? Gere um novo convite para o mesmo personagem, com os presentes, estrelas e progresso intactos.</p>
      <select aria-label="Jogador a recuperar" value={selected} disabled={busy} onChange={(event) => {
        setSelected(event.target.value)
        setLink('')
        setCopied(false)
      }}>
        <option value="">Escolha o jogador</option>
        {players.map((player) => <option key={player.id} value={player.id}>{player.name}</option>)}
      </select>
      <button className="button button--secondary" type="button" disabled={!selected || busy} onClick={() => void generate()}>
        {busy ? 'Gerando…' : 'Gerar link de recuperação'}
      </button>
      {link && players.some((player) => player.id === selected) && (
        <div className="player-recovery__invite">
          <QRCodeSVG value={link} size={156} marginSize={2} title="QR Code de recuperação" />
          <input readOnly value={link} aria-label="Link de recuperação" onFocus={(event) => event.target.select()} />
          <button className="button" type="button" onClick={() => void copy()}>{copied ? 'Copiado!' : 'Copiar link'}</button>
          <p>Entregue o link somente a este jogador. Válido por 10 minutos e para um único uso.</p>
        </div>
      )}
      {error && <p className="form-error" role="alert">{error}</p>}
    </section>
  )
}
