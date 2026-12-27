import type { CSSProperties } from 'react'

// Coordinates measured against the 1000 × 563 lounge preview.
const lights = [
  [151, 35], [181, 29], [218, 24], [243, 12], [277, 16], [322, 26],
  [365, 20], [390, 12], [423, 22], [461, 25], [497, 14], [529, 15],
  [575, 32], [726, 23], [760, 20], [815, 25], [853, 19],
  [910, 82], [931, 91], [947, 82], [904, 103], [968, 121],
  [880, 169], [895, 164], [946, 165], [966, 160], [881, 200],
  [900, 205], [921, 204], [949, 203], [974, 194], [868, 241],
  [888, 237], [912, 229], [937, 238], [970, 237], [990, 246],
  [857, 280], [870, 296], [891, 299], [910, 293], [975, 281], [992, 286],
]

export function LoungeLights() {
  return (
    <div className="lounge__lights" aria-hidden="true">
      {lights.map(([x, y], index) => (
        <span key={index} style={{
          '--light-x': `${x / 10}%`,
          '--light-y': `${y / 563 * 100}%`,
          '--light-delay': `${-(index % 7) * 0.35}s`,
        } as CSSProperties} />
      ))}
    </div>
  )
}
