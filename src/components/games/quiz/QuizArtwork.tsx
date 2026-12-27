import abaporuPhoto from '../../../assets/quiz/abaporu-malba.jpg'

export function QuizArtwork({ revealed }: { revealed: boolean }) {
  return (
    <figure className="quiz-artwork">
      <div className="quiz-artwork__frame">
        <img src={abaporuPhoto} alt="O quadro Abaporu, com uma figura sentada, um cacto e um sol" />
      </div>
      <figcaption>
        {revealed ? <>
          Foto: <a href="https://commons.wikimedia.org/wiki/File:Abaporu_en_el_MALBA.jpg" target="_blank" rel="noreferrer">Archer2025</a> · <a href="https://creativecommons.org/licenses/by/4.0/" target="_blank" rel="noreferrer">CC BY 4.0</a>
        </> : 'Foto: Archer2025 · CC BY 4.0'}
      </figcaption>
    </figure>
  )
}
