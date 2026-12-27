type GiftPileProps = {
  count: number
}

export function GiftPile({ count }: GiftPileProps) {
  return (
    <div className="gift-pile" aria-label={`${count} presentes de Natal`}>
      {Array.from({ length: count }, (_, index) => (
        <div
          className={`gift-pile__box gift-pile__box--${index % 4 + 1}`}
          key={index + 1}
          aria-label={`Presente número ${index + 1}`}
        >
          <span>{index + 1}</span>
        </div>
      ))}
    </div>
  )
}
