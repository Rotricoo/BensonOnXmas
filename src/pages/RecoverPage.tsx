import { useState } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { getOwnPlayer, getRoomInfo, recoverPlayer } from '../lib/rooms'
import { errorMessage } from '../lib/supabase'

export function RecoverPage() {
  const { code = '', token = '' } = useParams()
  const navigate = useNavigate()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  async function recover() {
    if (busy) return
    setBusy(true)
    setError('')
    try {
      const roomCode = await recoverPlayer(token)
      navigate(`/join/${roomCode}`, { replace: true })
    } catch (cause) {
      // A retry after an interrupted response may already own the player.
      try {
        const room = await getRoomInfo(code)
        if (await getOwnPlayer(room.id)) {
          navigate(`/join/${room.code}`, { replace: true })
          return
        }
      } catch {
        // Show the original recovery error.
      }
      setError(errorMessage(cause))
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className="panel panel--player">
      <h1>Volte ao Natal!</h1>
      <p>Recupere seu personagem, estrelas e presente usando o convite enviado pelo host.</p>
      <button className="button" disabled={busy} onClick={() => void recover()}>{busy ? 'Recuperando…' : 'Recuperar meu jogador'}</button>
      {error && <p className="form-error" role="alert">{error}</p>}
      {error && <Link to={`/join/${code}`}>Voltar ao convite da sala</Link>}
    </main>
  )
}
