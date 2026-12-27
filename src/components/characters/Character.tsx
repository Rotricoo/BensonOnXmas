import type { ReactNode } from 'react'
import type { CharacterDefinition } from '../../data/characters'

type CharacterProps = {
  character: CharacterDefinition
  photo?: string
  face?: ReactNode
}

export function Character({ character, photo, face }: CharacterProps) {
  return (
    <div className={`character character--${character.id}`}>
      {(photo || face) && (
        <div className="character__face">
          {face ?? <img src={photo} alt="" />}
        </div>
      )}
      <img className="character__body" src={character.image} alt={character.name} />
    </div>
  )
}
