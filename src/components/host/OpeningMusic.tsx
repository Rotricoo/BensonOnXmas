import { useEffect, useState } from "react";
import { getOpeningTrack, saveOpeningTrack } from "../../lib/openingTrack";

export function OpeningMusic() {
  const [name, setName] = useState("");
  const [error, setError] = useState("");
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    getOpeningTrack()
      .then((file) => setName(file instanceof File ? file.name : file ? "Áudio selecionado" : ""))
      .catch(() => {});
  }, []);

  async function select(file?: File) {
    if (!file) return;
    setSaving(true);
    setError("");
    try {
      const context = new AudioContext();
      try {
        await context.decodeAudioData(await file.arrayBuffer());
      } finally {
        await context.close();
      }
      await saveOpeningTrack(file);
      setName(file.name);
    } catch {
      setError("Não foi possível abrir ou salvar a música. Tente um arquivo MP3, WAV ou M4A.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <section className="panel__section">
      <h2>Música da abertura</h2>
      <p className="panel__note">
        Selecione ATTENTION! no computador. A música tocará na tela verde até a troca de tela, com fade-out. Reabra a tela da TV depois de selecionar.
      </p>
      <input
        type="file"
        aria-label="Selecionar música da abertura"
        accept="audio/*,.mp3,.m4a,.wav"
        disabled={saving}
        onChange={(event) => void select(event.target.files?.[0])}
      />
      {name && (
        <p className="panel__note" role="status">
          ✓ {name}
        </p>
      )}
      {error && (
        <p className="form-error" role="alert">
          {error}
        </p>
      )}
    </section>
  );
}
