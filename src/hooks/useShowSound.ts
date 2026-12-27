import { useCallback, useEffect, useRef } from 'react'
import type { GameState, GameRound } from '../lib/games'
import type { Room } from '../lib/rooms'
import { getOpeningTrack } from '../lib/openingTrack'

type Sound = 'attention' | 'ready' | 'win' | 'bomb' | 'finale'

const melodies: Record<Sound, number[]> = {
  attention: [392, 523, 659, 523, 784, 1047],
  ready: [523, 659, 784],
  win: [523, 659, 784, 1047],
  bomb: [130, 93, 65],
  finale: [523, 659, 784, 1047, 784, 1047],
}

// Jingle Bells (public-domain melody), played with quiet bell tones.
const musicNotes = [
  659, 659, 659, 0, 659, 659, 659, 0,
  659, 784, 523, 587, 659, 0, 0, 0,
  698, 698, 698, 698, 698, 659, 659, 659,
  659, 587, 587, 659, 587, 784, 0, 0,
  659, 659, 659, 0, 659, 659, 659, 0,
  659, 784, 523, 587, 659, 0, 0, 0,
  698, 698, 698, 698, 698, 659, 659, 659,
  784, 784, 698, 587, 523, 0, 0, 0,
]
const bassNotes = [262, 294, 196, 262]
const beatDuration = 0.43

function tone(
  context: AudioContext, output: AudioNode, frequency: number,
  time: number, duration: number, volume: number, type: OscillatorType = 'sine',
) {
  const oscillator = context.createOscillator()
  const gain = context.createGain()
  oscillator.type = type
  oscillator.frequency.setValueAtTime(frequency, time)
  gain.gain.setValueAtTime(0.001, time)
  gain.gain.exponentialRampToValueAtTime(volume, time + Math.min(0.015, duration / 3))
  gain.gain.exponentialRampToValueAtTime(0.001, time + duration)
  oscillator.connect(gain)
  gain.connect(output)
  oscillator.start(time)
  oscillator.stop(time + duration + 0.01)
  oscillator.onended = () => { oscillator.disconnect(); gain.disconnect() }
  return oscillator
}

function playSound(context: AudioContext, output: AudioNode, sound: Sound) {
  const start = context.currentTime
  melodies[sound].forEach((frequency, index) => {
    const duration = sound === 'attention' ? 0.24 : 0.18
    tone(context, output, frequency, start + index * (sound === 'attention' ? 0.16 : 0.12), duration,
      sound === 'attention' ? 0.2 : 0.12, sound === 'bomb' || sound === 'attention' ? 'triangle' : 'sine')
  })
}

function playRoulette(context: AudioContext, output: AudioNode, round: GameRound, now: number) {
  const nodes: OscillatorNode[] = []
  const attempts = round.roulette_attempts?.length ?? 1
  const start = Date.parse(round.reveal_at) - attempts * 4000
  for (let attempt = 0; attempt < attempts; attempt++) {
    const offset = start + attempt * 4000 - now
    if (offset + 2900 <= 0) continue
    let elapsed = 0
    while (elapsed < 2900) {
      if (offset + elapsed >= 0) {
        nodes.push(tone(context, output, 290 + (elapsed % 180), context.currentTime + (offset + elapsed) / 1000, 0.033, 0.1, 'square'))
      }
      elapsed += 48 + 210 * (elapsed / 2900) ** 2
    }
    if (offset + 2900 >= 0) {
      nodes.push(tone(context, output, 784, context.currentTime + (offset + 2900) / 1000, 0.18, 0.12))
    }
  }
  return nodes
}

// Only the shared TV creates audio. Press M there once to enable music and effects.
export function useShowSound(room?: Room, gameState?: GameState) {
  const contextRef = useRef<AudioContext | null>(null)
  const outputRef = useRef<GainNode | null>(null)
  const rouletteNodes = useRef<OscillatorNode[]>([])
  const opening = useRef<{ source: AudioBufferSourceNode; gain: GainNode } | null>(null)
  const openingGeneration = useRef(0)
  const enabled = useRef(false)
  const previous = useRef('')
  const stageRef = useRef(room?.stage)
  const beat = useRef(0)
  const nextBeat = useRef(0)
  const hasRoom = Boolean(room)

  const stopOpening = useCallback(() => {
    openingGeneration.current += 1
    const context = contextRef.current
    const track = opening.current
    opening.current = null
    if (!context || !track) return
    const time = context.currentTime
    const end = time + 1.2
    track.gain.gain.cancelScheduledValues(time)
    track.gain.gain.setValueAtTime(Math.max(0.001, track.gain.gain.value), time)
    track.gain.gain.linearRampToValueAtTime(0.001, end)
    track.source.stop(end)
  }, [])

  const startOpening = useCallback(async (context: AudioContext, output: GainNode) => {
    stopOpening()
    const generation = openingGeneration.current
    try {
      const track = await getOpeningTrack()
      if (generation !== openingGeneration.current || !enabled.current || stageRef.current !== 'attention') return
      if (!track) return
      const buffer = await context.decodeAudioData(await track.arrayBuffer())
      if (generation !== openingGeneration.current || !enabled.current || stageRef.current !== 'attention') return
      const source = context.createBufferSource()
      const gain = context.createGain()
      const start = context.currentTime
      source.buffer = buffer
      source.loop = true
      source.connect(gain)
      gain.connect(output)
      gain.gain.setValueAtTime(0.8, start)
      opening.current = { source, gain }
      source.onended = () => {
        source.disconnect()
        gain.disconnect()
        if (opening.current?.source === source) opening.current = null
      }
      source.start(start)
    } catch {
      // The lounge music and other effects remain available.
    }
  }, [stopOpening])

  useEffect(() => { stageRef.current = room?.stage }, [room?.stage])

  useEffect(() => {
    if (!hasRoom) return

    async function toggle(event: KeyboardEvent) {
      if (event.key.toLowerCase() !== 'm' || event.repeat) return
      if (enabled.current) {
        enabled.current = false
        stopOpening()
        const context = contextRef.current
        if (context && outputRef.current) outputRef.current.gain.setValueAtTime(0, context.currentTime)
        return
      }
      try {
        const context = contextRef.current ?? new AudioContext()
        contextRef.current = context
        if (!outputRef.current) {
          outputRef.current = context.createGain()
          outputRef.current.connect(context.destination)
        }
        await context.resume()
        outputRef.current.gain.setValueAtTime(0.8, context.currentTime)
        enabled.current = true
        nextBeat.current = context.currentTime + 0.1
        if (stageRef.current === 'attention') void startOpening(context, outputRef.current)
        else playSound(context, outputRef.current, 'ready')
      } catch {
        enabled.current = false
      }
    }

    const timer = window.setInterval(() => {
      const context = contextRef.current
      const output = outputRef.current
      if (!enabled.current || !context || !output || context.state !== 'running' || stageRef.current !== 'lounge') return
      if (nextBeat.current < context.currentTime) nextBeat.current = context.currentTime + 0.03
      while (nextBeat.current < context.currentTime + 0.3) {
        const index = beat.current % musicNotes.length
        const note = musicNotes[index]
        if (note) tone(context, output, note, nextBeat.current, 0.3, 0.024, 'triangle')
        if (index % 4 === 0) tone(context, output, bassNotes[(index / 4) % bassNotes.length], nextBeat.current, 0.62, 0.013)
        beat.current += 1
        nextBeat.current += beatDuration
      }
    }, 150)

    window.addEventListener('keydown', toggle)
    return () => {
      window.clearInterval(timer)
      window.removeEventListener('keydown', toggle)
    }
  }, [hasRoom, startOpening, stopOpening])

  useEffect(() => () => {
    void contextRef.current?.close()
    contextRef.current = null
    outputRef.current = null
    enabled.current = false
  }, [])

  const round = gameState?.round
  const eliminated = gameState?.bomb?.last_eliminated_player_id
  const clockOffset = gameState?.clockOffset ?? 0
  const soundKey = [room?.stage, room?.finale_status, round?.id, round?.status, eliminated].join('|')

  useEffect(() => {
    if (!room) return
    const old = previous.current
    previous.current = soundKey
    const context = contextRef.current
    const output = outputRef.current
    if (!old || old === soundKey || !enabled.current || !context || !output || context.state !== 'running') return
    const [oldStage, oldFinale, oldRound, oldStatus, oldEliminated] = old.split('|')
    if (oldStage === 'attention' && room.stage !== 'attention') stopOpening()
    if (round?.id !== oldRound || round?.status !== 'roulette') {
      for (const node of rouletteNodes.current) {
        try { node.stop() } catch { /* Already finished. */ }
      }
      rouletteNodes.current = []
    }

    if (room.finale_status === 'completed' && oldFinale !== 'completed') playSound(context, output, 'finale')
    else if (round?.status === 'completed' && oldStatus !== 'completed') playSound(context, output, 'win')
    else if (eliminated && oldEliminated !== eliminated) playSound(context, output, 'bomb')
    else if (round?.status === 'roulette' && oldRound !== round.id) rouletteNodes.current = playRoulette(context, output, round, Date.now() + clockOffset)
    else if (round?.status === 'playing' && oldStatus !== 'playing') playSound(context, output, 'ready')
    else if (room.stage !== oldStage) {
      if (room.stage === 'attention') void startOpening(context, output)
      else if (room.stage === 'lounge') playSound(context, output, 'ready')
    }
  }, [soundKey, room, round, eliminated, clockOffset, startOpening, stopOpening])
}
