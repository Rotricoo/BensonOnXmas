import { memorySymbols } from '../../../lib/games'
import type { MemorySymbol } from '../../../lib/games'

type MemorySequenceProps = {
  symbols: (MemorySymbol | null)[]
}

export function MemorySequence({ symbols }: MemorySequenceProps) {
  return (
    <div className="memory-sequence" aria-label="Sequência de símbolos natalinos">
      {symbols.map((symbol, index) => (
        <span
          key={index}
          className={`memory-sequence__symbol${symbol ? '' : ' memory-sequence__symbol--empty'}`}
          aria-label={`${index + 1}. ${symbol ? memorySymbols[symbol].label : 'Vazio'}`}
        >
          {symbol ? memorySymbols[symbol].emoji : '·'}
        </span>
      ))}
    </div>
  )
}
