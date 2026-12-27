import type { Player } from "../../lib/rooms";
import type { GameState } from "../../lib/games";
import type { GiftState } from "../../lib/gifts";
import { getPlayerCharacter } from "../../data/characters";
import { Character } from "../characters/Character";

type FinaleShowProps = {
  players: Player[];
  gameState: GameState;
  giftState: GiftState;
};

export function FinaleShow({ players, gameState, giftState }: FinaleShowProps) {
  const ranking = [...players].sort((first, second) => (gameState.wins[second.id] ?? 0) - (gameState.wins[first.id] ?? 0));
  const bestScore = ranking[0] ? (gameState.wins[ranking[0].id] ?? 0) : 0;
  const champions = ranking.filter((player) => bestScore > 0 && gameState.wins[player.id] === bestScore);
  const bonusChampion = giftState.bonus_finalists?.find((entry) => entry.final_rank === 1);
  const bonusWinnerName = players.find((player) => player.id === bonusChampion?.player_id)?.name;

  function renderCard(player: Player) {
    const numbers = giftState.gifts.filter((gift) => gift.owner_player_id === player.id).map((gift) => gift.number);
    const extraNumbers = (giftState.bonus_gifts ?? []).filter((gift) => gift.owner_player_id === player.id).map((gift) => gift.number);
    const stars = gameState.wins[player.id] ?? 0;
    const rank = ranking.findIndex((entry) => (gameState.wins[entry.id] ?? 0) === stars) + 1;
    return (
      <article className={`finale__card${champions.some((champion) => champion.id === player.id) ? " finale__card--champion" : ""}`} key={player.id}>
        <div className="finale__portrait">
          <Character character={getPlayerCharacter(player.character_id)} photo={player.photo} illustrated={player.illustrated_avatar} />
        </div>
        <div className="finale__card-info">
          <strong>
            {rank === 1 && bestScore > 0 ? "🏆" : `#${rank}`} {player.name}
          </strong>
          <span className="finale__card-stars">{stars > 0 ? "★".repeat(stars) : "0 ★"}</span>
          <div className="finale__card-gifts">
            {numbers.length > 0 ? (
              <span className="finale__card-gift">{numbers.map((number) => `Gift ${number}`).join(" · ")}</span>
            ) : (
              <span className="finale__card-gift">Presente reservado</span>
            )}
            {extraNumbers.length > 0 && (
              <span className="finale__card-gift finale__card-gift--extra">+ {extraNumbers.map((number) => `Gift ${number}`).join(" · ")}</span>
            )}
          </div>
        </div>
      </article>
    );
  }

  return (
    <section className="finale finale--celebration" aria-label="Resultado final">
      <header className="finale__header">
        <p className="finale__brand">Benson ON Xmas</p>
        <h2>Christmas saved! 🎄</h2>
        <p>A bichona verde tentou, mas vocês recuperaram o Natal!</p>
      </header>
      <div className="finale__champion-banner">
        <strong>{champions.length > 1 ? "Campeões do Natal" : champions.length === 1 ? "Campeão do Natal" : "Parabéns a todos!"}</strong>
        {bonusWinnerName && <span>Vencedor dos extras: {bonusWinnerName} ★</span>}
      </div>
      <div className="finale__ranking">
        {champions.length > 0 && <div className="finale__winners">{champions.map(renderCard)}</div>}
        {ranking.some((player) => !champions.includes(player)) && (
          <div className="finale__cards">{ranking.filter((player) => !champions.includes(player)).map(renderCard)}</div>
        )}
      </div>
      <footer>Agora é hora de abrir os presentes. Merry Christmas, babes! ♥</footer>
    </section>
  );
}
