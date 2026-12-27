import { useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { createDemoRoom } from '../lib/demo'
import { errorMessage, supabase } from '../lib/supabase'
import lounge from '../assets/characters/lounge.png'

export function HomePage() {
  const navigate = useNavigate()
  const [botCount, setBotCount] = useState(2)
  const [creating, setCreating] = useState(false)
  const [error, setError] = useState('')

  async function startDemo() {
    if (creating) return
    setCreating(true)
    setError('')
    try {
      const room = await createDemoRoom(botCount)
      navigate(`/demo/${room.code}`)
    } catch (cause) {
      setError(errorMessage(cause))
    } finally {
      setCreating(false)
    }
  }

  return (
    <main className="home-page">
      <header className="home-page__header">
        <p className="panel__eyebrow">The Great Christmas Heist</p>
        <h1>Benson ON Xmas</h1>
        <p>A bichona verde roubou os presentes. Hora de salvar o Natal!</p>
      </header>
      <img className="home-page__lounge" src={lounge} alt="Christmas Lounge, a sala decorada do jogo" />
      <section className="home-page__modes" aria-label="Modos de jogo">
        <article className="home-page__mode">
          <h2>Create a Game</h2>
          <p>Reúna seus amigos, compartilhe a TV e entre no jogo pelo QR Code. Seis minigames, presentes reais e muita competição.</p>
          <Link className="button button--secondary" to="/host">Criar uma sala</Link>
        </article>
        <article className="home-page__mode home-page__mode--demo">
          <h2>Try a Demo</h2>
          <p>Jogue Mystery Number com bots, ganhe estrelas e troque presentes virtuais. Sem cadastro ou selfie.</p>
          <label className="home-page__bot-count">
            Adversários (nível médio)
            <select value={botCount} onChange={(event) => setBotCount(Number(event.target.value))} disabled={creating}>
              {[1, 2, 3, 4].map((count) => <option key={count} value={count}>{count} {count === 1 ? 'bot' : 'bots'}</option>)}
            </select>
          </label>
          <button className="button" type="button" disabled={creating || !supabase} onClick={() => void startDemo()}>
            {creating ? 'Preparando a demo…' : 'Play demo · 1 min'}
          </button>
          {error && <p role="alert" className="form-error">{error}</p>}
          {!supabase && <p className="panel__note">Conecte o Supabase para jogar a demo.</p>}
        </article>
      </section>
      <footer className="home-page__footer">Português (BR) · <a href="https://github.com/Rotricoo/BensonOnXmas">GitHub</a></footer>
    </main>
  )
}
