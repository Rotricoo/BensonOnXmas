import santa from '../assets/characters/santa.png'
import mrsClaus from '../assets/characters/mrs-claus.png'
import elf from '../assets/characters/elf.png'
import gingerbread from '../assets/characters/gingerbread.png'
import monster from '../assets/characters/monster.png'

export const playerCharacters = [
  { id: 'santa', name: 'Papai Noel', image: santa },
  { id: 'mrs-claus', name: 'Mamãe Noel', image: mrsClaus },
  { id: 'elf', name: 'Elfo de Natal', image: elf },
  { id: 'gingerbread', name: 'Biscoito de Gengibre', image: gingerbread },
] as const

export const hostCharacter = { id: 'monster', name: 'Bichona Verde', image: monster } as const


export type PlayerCharacterId = (typeof playerCharacters)[number]['id']
export type CharacterDefinition = (typeof playerCharacters)[number] | typeof hostCharacter

export function getPlayerCharacter(id: PlayerCharacterId) {
  return playerCharacters.find((character) => character.id === id) ?? playerCharacters[0]
}
