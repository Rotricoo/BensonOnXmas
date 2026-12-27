import type { ReactNode } from 'react'
import type { CharacterDefinition } from '../../data/characters'

type CharacterProps = {
  character: CharacterDefinition
  photo?: string
  face?: ReactNode
  illustrated?: boolean
}

export function Character({ character, photo, face, illustrated }: CharacterProps) {
  return (
    <div className={`character character--${character.id}`}>
      {(photo || face || illustrated) && (
        <div className="character__face">
          {face ?? (photo ? <img src={photo} alt="" /> : <div className="character__illustrated-face" aria-hidden="true"><i /><i /><b /></div>)}
        </div>
      )}
      <img className="character__body" src={character.image} alt={character.name} />
    </div>
  )
}
