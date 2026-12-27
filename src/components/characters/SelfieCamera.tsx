import { useEffect, useRef, useState } from 'react'
import type { CharacterDefinition } from '../../data/characters'
import { Character } from './Character'

type SelfieCameraProps = {
  character: CharacterDefinition
  onCapture: (photo: string) => void
  onCancel: () => void
}

export function SelfieCamera({ character, onCapture, onCancel }: SelfieCameraProps) {
  const videoRef = useRef<HTMLVideoElement>(null)
  const streamRef = useRef<MediaStream | null>(null)
  const [ready, setReady] = useState(false)
  const [error, setError] = useState('')

  useEffect(() => {
    let active = true

    async function openCamera() {
      if (!navigator.mediaDevices?.getUserMedia) {
        setError('A câmera precisa de HTTPS. Abra o link oficial do jogo.')
        return
      }

      try {
        const stream = await navigator.mediaDevices.getUserMedia({
          audio: false,
          video: { facingMode: 'user', width: { ideal: 720 }, height: { ideal: 720 } },
        })

        if (!active) {
          stream.getTracks().forEach((track) => track.stop())
          return
        }

        streamRef.current = stream
        if (videoRef.current) {
          videoRef.current.srcObject = stream
          await videoRef.current.play()
        }
      } catch (cause) {
        if (active) {
          setError(cause instanceof DOMException && cause.name === 'NotAllowedError'
            ? 'Acesso à câmera negado. Permita o acesso nos ajustes do navegador e tente novamente.'
            : 'Não foi possível abrir a câmera. Tente novamente ou feche outros apps que estejam usando a câmera.')
        }
      }
    }

    void openCamera()
    return () => {
      active = false
      streamRef.current?.getTracks().forEach((track) => track.stop())
      streamRef.current = null
    }
  }, [])

  function capture() {
    const video = videoRef.current
    if (!video || !video.videoWidth || !video.videoHeight || !video.clientHeight) return

    // Match the central object-fit: cover crop that the guest saw in the frame.
    const ratio = video.clientWidth / video.clientHeight
    const sourceRatio = video.videoWidth / video.videoHeight
    const width = sourceRatio > ratio ? video.videoHeight * ratio : video.videoWidth
    const height = sourceRatio > ratio ? video.videoHeight : video.videoWidth / ratio

    const canvas = document.createElement('canvas')
    canvas.width = 320
    canvas.height = Math.round(320 / ratio)
    const context = canvas.getContext('2d')
    if (!context) {
      setError('Não foi possível capturar a foto. Tente novamente.')
      return
    }

    // Mirror the snapshot in exactly the same way as the live selfie preview.
    context.translate(canvas.width, 0)
    context.scale(-1, 1)
    context.drawImage(
      video,
      (video.videoWidth - width) / 2,
      (video.videoHeight - height) / 2,
      width,
      height,
      0,
      0,
      canvas.width,
      canvas.height,
    )

    const photo = canvas.toDataURL('image/jpeg', 0.75)
    if (photo.length > 120000) {
      setError('A foto ficou grande demais. Tire outra selfie.')
      return
    }
    onCapture(photo)
  }

  return (
    <section className="selfie-camera" aria-label="Câmera de selfie">
      <p>Encaixe seu rosto no personagem.</p>
      <Character
        character={character}
        face={<video ref={videoRef} autoPlay muted playsInline onCanPlay={() => setReady(true)} />}
      />
      {error && <p role="alert">{error}</p>}
      {!ready && !error && <p role="status">Abrindo câmera frontal…</p>}
      <div className="panel__actions">
        <button className="button" type="button" disabled={!ready || Boolean(error)} onClick={capture}>Tirar selfie</button>
        <button className="button button--secondary" type="button" onClick={onCancel}>Cancelar</button>
      </div>
    </section>
  )
}
