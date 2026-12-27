import { EmergencyLetter } from "./EmergencyLetter";
import { Lounge } from "./Lounge";
import type { GameState } from "../../lib/games";
import type { GiftState } from "../../lib/gifts";
import type { Player, Room, Stage } from "../../lib/rooms";

type PresentationContentProps = {
  stage: Stage;
  room?: Room;
  players?: Player[];
  giftState?: GiftState;
  gameState?: GameState;
  now: number;
};

export function PresentationContent({ stage, room, players = [], giftState, gameState, now }: PresentationContentProps) {
  return (
    <>
      {stage === "attention" && <h1 className="show__attention">CAN I HAVE YOUR ATTENTION?</h1>}
      {stage === "warning" && <EmergencyLetter />}
      {stage === "lounge" && <Lounge room={room} players={players} giftState={giftState} gameState={gameState} now={now} />}
    </>
  );
}
