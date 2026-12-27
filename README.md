# Benson ON Xmas

A Christmas party game where guests recover stolen gifts by competing in challenges on their phones, with the host presenting the action on a shared TV.

## Development

```sh
npm install
npm run dev
```

### Connect Supabase

1. Create a Supabase project and enable anonymous sign-ins in Authentication.
2. Run the migration files in the `supabase/` folder in numerical order, from `001_rooms.sql` to `021_sync_and_finale.sql`, using the SQL Editor.
3. Copy `.env.example` to `.env.local` and set the project URL and publishable key.
4. Restart the development server.

The host and guests receive anonymous sessions. A QR code carries the randomly generated room code. Room and player records are accessible only to members of the room via Row Level Security. A guest can view basic room metadata using the invitation code before joining. The cropped, compressed JPEG selfies are saved with player records for this small party game.

### Screens

| Route | Purpose |
| --- | --- |
| `/host` | Create or resume a live room |
| `/host/:code` | Private host dashboard |
| `/room/:code` | Christmas show and synchronized lounge |
| `/join/:code` | Mobile character creation and selfie camera |
| `/room/preview` | Local show preview |
| `/join/preview` | Local character and camera preview |

Open the private dashboard from /host, then open the TV presentation in a separate window and share only that window. Preview mode retains the keyboard controls. The host dashboard includes a synchronized miniature of the presentation and a private event history with scores and gift ownership; press M in the separate TV window to toggle low-volume looping music and sound effects. Reset Game restarts the same room after confirmation, clearing rounds, rewards, gifts, stars and final awards while keeping the guest profiles, QR code and room configuration. Reset completo also deletes guest profiles and invalidates recovery links. The host can create a single-use, ten-minute recovery link to transfer an existing player to another session without losing their game progress.

Set `VITE_PUBLIC_GAME_URL` to the public HTTPS deployment (for example, `https://benson-on-xmas.vercel.app`). The invitation QR code uses that address even when the host is running the app locally. A host and guest must use separate browser sessions when testing on one device.

## Gift draw and missions

Number each physical gift from 1 to the configured gift count. In the private host dashboard, draw the gifts once all expected players are present (at least two). Each joined player receives one random gift; surplus numbers remain reserved. Joining closes when the draw starts.

The host spins the roulette and starts the selected minigame. Supabase calculates the winner and draws a random available mission. Only the winner can activate, choose targets or keep the gifts unchanged. The host can cancel an unfinished mission. The gift assignments and mission state synchronize to all players and the TV.

- **Gift Swap:** the winner chooses a player to exchange gifts with.
- **Santa's Peek:** secretly inspect another player's gift and confirm when finished.
- **Steal & Reveal:** inspect another gift, then choose to swap or keep.
- **Double Trouble:** choose two other players to exchange gifts.
- **Christmas Shield:** protect the winner's current gift against an unwanted exchange. The shield is consumed when it blocks an exchange.
- **Christmas Chaos:** the winner keeps their gift; other unprotected players exchange gifts in a random cycle. Shields protect the other players and are consumed.

Missions avoid repeats until all available types have been awarded. Gift updates run transactionally in Supabase.

## Minigames

The roulette makes up to two random attempts. If both games have been played in the current phase, it advances clockwise to the next available game. Only an unplayed game can begin, and the roulette stops when every enabled game has been played. **Mystery Number**, **Christmas Memory**, **Gift Catch**, **Pass the Bomb**, **Santa Says** and **Christmas Quiz** are available.

**Mystery Number:** the host starts a five-second countdown, then the guests have 22 seconds to submit one whole-number guess from 1 to 100. The server keeps the target secret, chooses the closest guess, breaks ties using submission time, and automatically awards a star and a gift mission. If no guest responds, the round finishes without a winner.

**Christmas Memory:** the host starts each level with a five-second countdown. The TV displays four Christmas symbols in order, then hides them. Guests have 18 seconds to reproduce the sequence on their phones. Incorrect or missing answers eliminate a player from this minigame. Each surviving level adds a symbol, up to eight symbols. If nobody gets a level exactly right, the highest number of correctly placed symbols wins, with submission time breaking ties. If everyone times out, the previous correct level determines the winner; a first-level timeout without any answers has no winner.

**Gift Catch:** all players see the same continuously generated falling presents, which speed up over time. Tap with either or both fingers to catch a present. Regular and golden presents add one and three points respectively. Missing a present is allowed. Touching coal eliminates the player from this minigame. There is no fixed time limit; the round ends when at most one player remains, and the highest accumulated score wins, even if that player was eliminated. Coal stops collection without deducting points. If the round stalls because players stop collecting, the host can use the emergency scoring control. The database still determines the winner from recorded points. The server validates one catch per item per player within its falling window. Timed Gift Catch rounds started before migration 007 retain their original rules.

**Pass the Bomb:** the server randomly assigns a bomb with a secret fuse. The player holding it can tap another active player to pass it. Passing does not reset the fuse. Whoever holds it when it explodes is eliminated, and the server starts a new fuse with a randomly selected survivor. The last player standing wins a star and a mission.

**Santa Says:** the TV displays a command and guests tap the matching Christmas symbol only when the command begins with “Santa says”. If the prefix is missing, stay still. Incorrect taps and missed valid commands eliminate players. If everyone fails a command, another command is played with the same players. The answer window shortens as the game progresses, with at least three seconds to respond. The last remaining player wins; after twelve commands, correct taps and reaction time settle a tie. The host can run a practice command before starting, without points or elimination.

**Christmas Quiz:** eight questions are randomly selected and presented in mixed category order, two from each of the Natal, Pop Culture, Australia and Brasil categories. The nineteen host-approved questions are in Portuguese and separated by phase difficulty. Earlier quiz rounds retain their original questions. Four answer choices are shuffled for each question. Guests have eighteen seconds (fifteen in phase two) to lock in one answer. The correct answer is revealed for five seconds, followed by a four-second preparation interval before the next question. The host controls when the detailed quiz result appears and closes. Each correct answer adds one point; ties are settled by the total time taken to answer correctly. If nobody answers correctly, there is no winner.

## Grande final

The host selects the actual joined players who return gifts, privately in the lounge before the draw. New rooms have six regular rounds. They play all regular games and receive missions normally. When the regular games and missions are complete, the server returns those gifts and counts the unassigned extras. The top eligible players qualify in order of regular stars, including every player tied at the cutoff. If there are two extras and exactly two finalists, the best remaining eligible player gets a wildcard; if tied for that wildcard, the server draws randomly. With at least two finalists, they compete in a second phase of six harder minigames without gift-exchange missions. The mystery number range increases to 200, memory starts with five symbols, catches and Santa commands speed up, Santa adds snowman and candy symbols, the bomb fuse shortens, and the quiz uses distinct harder questions. The server ranks finalists by bonus stars, then quiz points and correct-answer time; exact ties are drawn randomly. The finalists choose their numbered gifts on their phones in rank order, repeating that order if more prizes than finalists remain. If the player of the turn cannot recover their session, the host can draw a random available extra for that player using the emergency control. The final TV screen and phones show the awards.

## Multiplayer synchronization

The client uses a single room snapshot RPC to read the room, gift changes and current game consistently. Only the dashboard requests detailed history, once for each completed round. Spectators poll less frequently during the extras phase; the host, TV and eligible players request automatic game progression when needed. The dashboard displays the most recent snapshot latency.

## Upcoming milestones

1. Multi-device testing.


### Quiz artwork credit

- [Abaporu en el MALBA.jpg](https://commons.wikimedia.org/wiki/File:Abaporu_en_el_MALBA.jpg), photo by Archer2025, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The quiz uses a reduced-size copy, visually cropped to the framed artwork. Painting: Tarsila do Amaral, *Abaporu* (1928), [MALBA collection](https://coleccion.malba.org.ar/Detail/objects/201).
