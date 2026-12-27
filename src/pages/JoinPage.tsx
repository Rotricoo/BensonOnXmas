import { useEffect, useState } from 'react'
import type { FormEvent } from 'react'
import { Link, useParams } from 'react-router-dom'
import { Character } from '../components/characters/Character'
import { SelfieCamera } from '../components/characters/SelfieCamera'
import { PlayerController } from '../components/player/PlayerController'
import { getPlayerCharacter, playerCharacters } from '../data/characters'
import type { PlayerCharacterId } from '../data/characters'
import { getOwnPlayer, getRoomInfo, joinRoom } from '../lib/rooms'
import type { Player, RoomInfo } from '../lib/rooms'
import { errorMessage } from '../lib/supabase'

export function JoinPage() {
  const { code = 'preview' } = useParams()
  const isPreview = code === 'preview'
  const [room, setRoom] = useState<RoomInfo>()
  const [joinedPlayer, setJoinedPlayer] = useState<Player | null>(null)
  const [name, setName] = useState('')
  const [victoryPhrase, setVictoryPhrase] = useState('')
  const [characterId, setCharacterId] = useState<PlayerCharacterId>('santa')
  const [photo, setPhoto] = useState('')
  const [cameraOpen, setCameraOpen] = useState(false)
  const [loadingError, setLoadingError] = useState('')
  const [submitError, setSubmitError] = useState('')
  const [joining, setJoining] = useState(false)

  const character = getPlayerCharacter(characterId)

  useEffect(() => {
    if (isPreview) return
    let active = true
    async function loadRoom() {
      try {
        const info = await getRoomInfo(code)
        const player = await getOwnPlayer(info.id)
        if (active) {
          setRoom(info)
          setJoinedPlayer(player)
        }
      } catch (cause) {
        if (active) setLoadingError(errorMessage(cause))
      }
    }
    void loadRoom()
    return () => { active = false }
  }, [code, isPreview])

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (isPreview || !photo || joining) return
    setJoining(true)
    setSubmitError('')
    try {
      setJoinedPlayer(await joinRoom(code, { name, characterId, victoryPhrase, photo }))
    } catch (cause) {
      setSubmitError(errorMessage(cause))
    } finally {
      setJoining(false)
    }
  }

  if (!isPreview && !room) {
    return (
      <main className="panel panel--player">
        <h1>{loadingError ? 'Sala indisponível' : 'Buscando a sala…'}</h1>
        {loadingError && <p role="alert">{loadingError}</p>}
      </main>
    )
  }

  if (room?.is_host) {
    return (
      <main className="panel panel--player">
        <h1>Você é o host!</h1>
        <p>Abra o convite em outro dispositivo para entrar como jogador.</p>
        <Link className="button" to={`/room/${code}`}>Voltar à TV</Link>
      </main>
    )
  }

  if (joinedPlayer) {
    return <PlayerController code={code} player={joinedPlayer} />
  }

  return (
    <main className="panel panel--player">
      {isPreview ? <Link className="panel__back" to="/host">← Host dashboard</Link> : <p className="panel__eyebrow">{room?.name}</p>}
      <h1>Crie seu personagem</h1>
      <p>Dê um rosto ao caos natalino.</p>
      <form className="player-profile" onSubmit={handleSubmit}>
        {cameraOpen ? (
          <SelfieCamera
            character={character}
            onCapture={(capturedPhoto) => {
              setPhoto(capturedPhoto)
              setCameraOpen(false)
            }}
            onCancel={() => setCameraOpen(false)}
          />
        ) : (
          <div className="player-profile__preview">
            <Character character={character} photo={photo} />
            <strong>{name || 'Seu nome'}</strong>
            {victoryPhrase && <p>“{victoryPhrase}”</p>}
          </div>
        )}
        <fieldset className="player-profile__options" disabled={cameraOpen || joining}>
          <legend>Escolha seu personagem</legend>
          {playerCharacters.map((item) => (
            <label key={item.id} className="player-profile__option">
              <input
                type="radio"
                name="character"
                value={item.id}
                checked={characterId === item.id}
                onChange={() => {
                  setCharacterId(item.id)
                  setPhoto('')
                }}
              />
              {item.name}
            </label>
          ))}
        </fieldset>
        {!cameraOpen && (
          <button className="button" type="button" onClick={() => setCameraOpen(true)} disabled={joining}>
            {photo ? 'Refazer selfie' : 'Abrir câmera'}
          </button>
        )}
        <label className="player-profile__field">
          Seu nome
          <input required value={name} maxLength={24} onChange={(event) => setName(event.target.value)} />
        </label>
        <label className="player-profile__field">
          Frase de vitória
          <input required value={victoryPhrase} maxLength={80} onChange={(event) => setVictoryPhrase(event.target.value)} />
        </label>
        {isPreview ? (
          <p className="panel__note">Prévia local. A selfie fica nesta aba.</p>
        ) : (
          <>
            <p className="panel__note">Seu personagem e sua selfie aparecerão na TV.</p>
            {submitError && <p className="form-error" role="alert">{submitError}</p>}
            <button className="button" type="submit" disabled={!photo || joining || cameraOpen || !name.trim() || !victoryPhrase.trim()}>
              {joining ? 'Entrando…' : 'Entrar no Christmas Lounge'}
            </button>
          </>
        )}
      </form>
    </main>
  )
}
