import { useEffect, useState } from 'react'
import type { FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { Character } from '../components/characters/Character'
import { SelfieCamera } from '../components/characters/SelfieCamera'
import { hostCharacter } from '../data/characters'
import { createRoom, getLatestHostRoom, resetRoomGame } from '../lib/rooms'
import type { Room, RoomSettings } from '../lib/rooms'
import { errorMessage, supabase } from '../lib/supabase'

export function HostPage() {
  const navigate = useNavigate()
  const [settings, setSettings] = useState<RoomSettings>({
    name: 'Benson ON Xmas', playerLimit: 7, giftCount: 9, roundCount: 6, hostPhoto: '',
  })
  const [latestRoom, setLatestRoom] = useState<Room | null>(null)
  const [creating, setCreating] = useState(false)
  const [error, setError] = useState('')
  const [cameraOpen, setCameraOpen] = useState(false)

  useEffect(() => {
    if (!supabase) return
    let active = true
    getLatestHostRoom()
      .then((room) => { if (active) setLatestRoom(room) })
      .catch((cause) => { if (active) setError(errorMessage(cause)) })
    return () => { active = false }
  }, [])

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!settings.hostPhoto) return
    setCreating(true)
    setError('')
    try {
      const room = await createRoom(settings)
      navigate(`/host/${room.code}`)
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setCreating(false)
    }
  }

  async function resetLatest() {
    if (!latestRoom || !window.confirm('Reiniciar esta sala? O progresso será apagado, e personagens e QR Code serão mantidos.')) return
    setCreating(true)
    setError('')
    try {
      await resetRoomGame(latestRoom.code)
      navigate(`/host/${latestRoom.code}`)
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setCreating(false)
    }
  }

  return (
    <main className="panel host-setup">
      <Link className="panel__back" to="/">← Home</Link>
      <p className="panel__eyebrow">The Great Christmas Heist · Host Dashboard</p>
      <h1>Benson ON Xmas</h1>
      <div className="panel__actions">
        <Link className="button button--secondary" to="/room/preview">Prévia da TV</Link>
        <Link className="button button--secondary" to="/join/preview">Prévia do jogador</Link>
      </div>
      <section className="panel__section">
        <h2>Configuração da sala</h2>
        {!supabase && <p className="panel__note">Conecte o Supabase para criar uma sala.</p>}
        <form className="room-form" onSubmit={handleSubmit}>
          <label className="room-form__field">
            Nome da sala
            <input required maxLength={50} value={settings.name} onChange={(event) => setSettings({ ...settings, name: event.target.value })} />
          </label>
          <div className="room-form__numbers">
            <label className="room-form__field">
              Jogadores
              <input type="number" required min={2} max={9} value={settings.playerLimit} onChange={(event) => setSettings({ ...settings, playerLimit: Number(event.target.value) })} />
            </label>
            <label className="room-form__field">
              Presentes
              <input type="number" required min={settings.playerLimit} max={20} value={settings.giftCount} onChange={(event) => setSettings({ ...settings, giftCount: Number(event.target.value) })} />
            </label>
          </div>
          <div className="room-form__field">
            Seu personagem · selfie obrigatória
            {cameraOpen ? <SelfieCamera character={hostCharacter} onCapture={(photo) => { setSettings({ ...settings, hostPhoto: photo }); setCameraOpen(false) }} onCancel={() => setCameraOpen(false)} /> : (
              <div className="host-dashboard__selfie">
                <Character character={hostCharacter} photo={settings.hostPhoto} />
                <button className="button button--secondary" type="button" onClick={() => setCameraOpen(true)}>{settings.hostPhoto ? 'Refazer selfie' : 'Tirar selfie'}</button>
              </div>
            )}
          </div>
          {error && <p className="form-error" role="alert">{error}</p>}
          <button className="button" type="submit" disabled={!supabase || creating || cameraOpen || !settings.hostPhoto}>
            {creating ? 'Criando sala…' : 'Criar sala'}
          </button>
        </form>
        {latestRoom && <div className="panel__actions host-setup__resume">
          <Link className="button button--secondary" to={`/host/${latestRoom.code}`}>Retomar {latestRoom.name}</Link>
          <button className="button button--danger" type="button" disabled={creating} onClick={() => void resetLatest()}>Reset Game</button>
        </div>}
      </section>
    </main>
  )
}
