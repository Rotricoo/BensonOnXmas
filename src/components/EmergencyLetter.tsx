const title = 'Christmas emergency'
const warning = [
  'A tão temida bichona verde chegou ao Benson!',
  'Quem é Grinch na fila do pão?',
  'Escondam a comida e os presentes...',
]
const punchline = 'Ops. Tarde demais.'
const mission = 'A bichona verde tomou conta de todos os presentes. Se quiserem sair daqui com alguma coisa nas mãos, vão ter que recuperá-los.'
const closing = "Good luck, and don't fuck it up."

export function EmergencyLetter() {
  return (
    <article className="show__letter emergency-letter" aria-label={title}>
      <div className="visually-hidden">
        {warning.map((text) => <p key={text}>{text}</p>)}
        <p>{punchline}</p>
        <p>{mission}</p>
        <p>{closing}</p>
      </div>
      <div className="emergency-letter__pages" aria-hidden="true">
        <div className="emergency-letter__page emergency-letter__page--warning">
          <h1>{title}</h1>
          {warning.map((text) => <p className="emergency-letter__line" key={text}>{text}</p>)}
          <p className="emergency-letter__punchline"><strong>{punchline}</strong></p>
        </div>
        <div className="emergency-letter__page emergency-letter__page--mission">
          <p>{mission}</p>
          <p className="emergency-letter__closing"><strong>{closing}</strong></p>
        </div>
      </div>
    </article>
  )
}
