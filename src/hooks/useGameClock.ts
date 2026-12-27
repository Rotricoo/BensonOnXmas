import { useEffect, useState } from 'react'
import type { GameState } from '../lib/games'

export function useGameClock(gameState?: GameState) {
  const [localTime, setLocalTime] = useState(Date.now)
  const hasRound = Boolean(gameState?.round)

  useEffect(() => {
    if (!hasRound) return

    const timer = window.setInterval(() => setLocalTime(Date.now()), 200)
    return () => window.clearInterval(timer)
  }, [hasRound])

  return localTime + (gameState?.clockOffset ?? 0)
}
