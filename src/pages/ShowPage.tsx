import { useCallback, useEffect, useRef, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { PresentationContent } from "../components/presentation/PresentationContent";
import { GiftHostControls } from "../components/host/GiftHostControls";
import { useRoom } from "../hooks/useRoom";
import { useShowSound } from "../hooks/useShowSound";
import { useGameClock } from "../hooks/useGameClock";
import { setRoomStage, stages } from "../lib/rooms";
import type { Stage } from "../lib/rooms";
import { errorMessage } from "../lib/supabase";

export function ShowPage() {
  const { code = "preview" } = useParams();
  const isPreview = code === "preview";
  const { state, error, connection, updateRoom, refreshRoom } = useRoom(isPreview ? null : code, "tv");
  const [previewStage, setPreviewStage] = useState<Stage>("attention");
  const [controlsVisible, setControlsVisible] = useState(false);
  const [controlError, setControlError] = useState("");
  const changingStage = useRef(false);
  const roomState = state?.room.code === code.toUpperCase() ? state : undefined;
  const stage = roomState?.room.stage ?? previewStage;
  const now = useGameClock(roomState?.gameState);
  useShowSound(roomState?.room, roomState?.gameState);
  const isHost = isPreview;

  const changeStage = useCallback(
    async (nextStage: Stage) => {
      if (!isHost || changingStage.current || nextStage === stage) return;
      if (isPreview) {
        setPreviewStage(nextStage);
        return;
      }

      changingStage.current = true;
      setControlError("");
      try {
        updateRoom(await setRoomStage(code, nextStage));
      } catch (cause) {
        setControlError(errorMessage(cause));
      } finally {
        changingStage.current = false;
      }
    },
    [code, isHost, isPreview, stage, updateRoom],
  );

  useEffect(() => {
    if (!isHost) return;

    function handleKeyDown(event: KeyboardEvent) {
      const isInteractive = event.target instanceof HTMLElement && ["INPUT", "TEXTAREA", "BUTTON", "A"].includes(event.target.tagName);

      switch (event.key.toLowerCase()) {
        case "1":
          void changeStage("attention");
          break;
        case "2":
          void changeStage("warning");
          break;
        case "3":
          void changeStage("lounge");
          break;
        case " ":
          if (isInteractive) return;
          event.preventDefault();
          void changeStage(stages[Math.min(stages.indexOf(stage) + 1, stages.length - 1)]);
          break;
        case "h":
          setControlsVisible((visible) => !visible);
          break;
        case "escape":
          setControlsVisible(false);
          break;
      }
    }

    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [changeStage, isHost, stage]);

  if (!isPreview && !roomState) {
    return (
      <main className="panel">
        <h1>{error ? "Não foi possível abrir a sala" : "Abrindo sala…"}</h1>
        {error && <p role="alert">{error}</p>}
        <Link to="/host">Host dashboard</Link>
      </main>
    );
  }

  return (
    <main className={`show show--${stage}`}>
      <PresentationContent
        stage={stage}
        room={roomState?.room}
        players={roomState?.players}
        giftState={roomState?.giftState}
        gameState={roomState?.gameState}
        now={now}
      />
      {isHost && (
        <button
          className="show__toggle"
          type="button"
          aria-label="Abrir controles do host"
          aria-expanded={controlsVisible}
          onClick={() => setControlsVisible((visible) => !visible)}
        >
          H
        </button>
      )}
      {isHost && controlsVisible && (
        <nav className="show__controls" aria-label="Controles do host">
          {!isPreview && <p className="show__connection">Conexão: {connection}</p>}
          {stages.map((item, index) => (
            <button key={item} type="button" onClick={() => void changeStage(item)} aria-pressed={stage === item}>
              {index + 1}. {item}
            </button>
          ))}
          {stage === "lounge" && roomState && (
            <GiftHostControls
              room={roomState.room}
              players={roomState.players}
              giftState={roomState.giftState}
              gameState={roomState.gameState}
              now={now}
              onUpdated={refreshRoom}
            />
          )}
          <Link to="/host">Host dashboard</Link>
        </nav>
      )}
      {(controlError || error) && (
        <p className="show__error" role="alert">
          {controlError || error}
        </p>
      )}
    </main>
  );
}
