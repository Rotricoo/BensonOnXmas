# Ho-ho-ho 🎄 Benson ON Xmas

**An interactive, real-time Christmas party game. One shared TV, phones as controllers and real presents at stake.**

[Try the one-minute solo demo](https://benson-on-xmas.vercel.app/demo) · [Create a multiplayer game](https://benson-on-xmas.vercel.app/host) · [Preview the TV experience](https://benson-on-xmas.vercel.app/room/preview) · [Preview character creation](https://benson-on-xmas.vercel.app/join/preview)

![Benson ON Xmas illustrated Christmas lounge, with a record player, fireplace and decorated Christmas tree](src/assets/characters/lounge.png)

*Built for a Brazilian Christmas celebration. The game's interface, instructions and quiz content are in Brazilian Portuguese (pt-BR), with English titles and expressions throughout.*

## Behind the project

Benson ON Xmas began as an idea for our Christmas Eve celebration on 24 December 2026. I wanted to turn a traditional gift exchange into a shared interactive experience, where friends could compete, laugh and influence each other's presents throughout the evening.

The story is simple. A mischievous green Christmas villain has taken control of all the presents, and the guests have to win them back. A shared TV acts as the stage, while each player's smartphone becomes their personal controller. Guests create their own festive character with a selfie, compete in a series of minigames and unlock missions that can change who takes each numbered gift home.

What started as a personal creative project became an opportunity to explore frontend development, real-time multiplayer, game design and the relationship between a React interface and a database-backed application.

## Try it yourself

Open the [solo demo](https://benson-on-xmas.vercel.app/demo), choose one to four automated opponents and play a quick round of Mystery Number. The TV and player controller appear side by side, with illustrated avatars, virtual gifts, live scoring and a Gift Swap mission. No sign-up form, camera or second device is required.

The demo uses its own Supabase room and the same authoritative scoring and gift rules as a live party. Bots generate independent guesses on the server and can win the round. The full multiplayer mode supports all six minigames.

## The experience

| | Feature |
| --- | --- |
| 📺 **Shared TV** | Animated story introduction, illustrated Christmas lounge, live characters, game roulette, scores and final celebration. |
| 📱 **Mobile controllers** | QR-code entry, anonymous sessions, custom festive characters and interactive minigames on each player's phone. |
| 🎁 **Gift missions** | Every participant receives a numbered provisional gift; winners can activate missions to swap, inspect or protect presents. |
| ⭐ **Competitive finale** | Wins earn stars. If gifts remain, qualifying players compete again for the extras. |
| 🎛️ **Host dashboard** | A private control panel with a live TV preview, game history, gift assignments, connection latency, player recovery and reset controls. |
| 🔄 **Real-time multiplayer** | Shared game state and server-side scoring help keep the TV and mobile controllers in sync. |

### Six minigames

| Minigame | Challenge |
| --- | --- |
| 🔢 Mystery Number | Guess the secret number. The closest guess wins, with response time breaking ties. |
| 🧠 Christmas Memory | Memorize a growing sequence of Christmas symbols and reproduce it on your phone. |
| 🎁 Gift Catch | Collect falling presents for points and avoid coal. The highest accumulated score wins. |
| 💣 Pass the Bomb | Pass the bomb to another active player before its secret fuse runs out. |
| 🎅 Santa Says | Follow the matching command only when Santa says it. |
| ❓ Christmas Quiz | Answer eight questions across Christmas, pop culture, Australia and Brazil. |

The game supports 2–9 guests, a configurable number of physical gifts, six gift missions and a possible second, more challenging round for extra presents. Read the [complete game rules](docs/game-rules.md) for more information.

## Real-world playtest

The game was used at our Christmas celebration with **seven players, seven numbered gifts and twelve minigame rounds**.

The evening was a success, and it also revealed genuine challenges with synchronization across devices, response windows and the clarity of some mission instructions. This led to a post-event iteration that introduced a consolidated room snapshot, reduced unnecessary spectator requests, longer preparation intervals, clearer mission prompts and a bonus wildcard for a more competitive finale.

A subsequent automated rehearsal used seven independent guest sessions and nine simultaneous views. All nine received the roulette and game-start updates, with 108 snapshot requests and zero request errors. This validated the revised communication path in a controlled test. A repeat seven-phone playthrough is the next validation milestone.

## My role & AI-assisted development

Benson ON Xmas is a collaborative, AI-assisted learning project.

| My role — Rodrigo Souza | AI-assisted implementation |
| --- | --- |
| Original concept, story and gameplay mechanics | PostgreSQL schema, SQL functions and database migrations |
| Visual direction, UI/UX design and character/lobby art direction | Supabase authentication, backend game logic and real-time synchronization |
| React frontend work, layout decisions and user interaction design | Assistance with React/TypeScript integration, debugging and technical refinement |
| Real-world testing, feedback, feature decisions and iteration | Troubleshooting, database validation and performance improvements |

I used AI as a development and learning partner, especially for backend technologies I am still learning. I directed the product and creative experience and worked on the frontend, while AI supported the more complex database and multiplayer implementation. The process helped me understand how client-side React, APIs and server-side game rules work together.

## Technology & architecture

| Layer | Technology |
| --- | --- |
| Frontend | React, TypeScript, Vite |
| Styling | SCSS with BEM-style class names |
| Routing and invites | React Router, QRCode React |
| Backend | Supabase |
| Database and game rules | PostgreSQL, SQL and PL/pgSQL |
| Authentication and updates | Supabase Auth and Realtime |
| Deployment | Vercel |

Each device has its own React interface. Supabase and PostgreSQL coordinate the shared state, validate answers, calculate winners and manage gift ownership. The host advances the presentation and games, while the server determines the results.

The project uses Row Level Security (RLS) to restrict room data to its members. A lightweight room snapshot API keeps the views synchronized, and detailed game history is loaded only when needed by the host dashboard.

### Project structure

```text
src/
├── assets/               # Character sprites, lounge artwork and quiz imagery
├── components/           # Feature-based React components
│   ├── characters/       # Avatar and selfie capture
│   ├── presentation/     # TV presentation, letter and lounge
│   ├── host/             # Controls, history, audio configuration and recovery
│   ├── player/           # Mobile controller and gift missions
│   ├── finale/           # Extra-gift introduction and final results
│   └── games/            # Shared game views and one folder per minigame
├── data/                 # Character definitions
├── hooks/                # Synchronization, game clock and TV audio
├── lib/                  # Supabase client and game, room and gift APIs
├── pages/                # Host, TV, join and recovery routes
└── styles/
    ├── main.scss         # Stylesheet entry point
    ├── _variables.scss   # Shared color palette
    ├── host/             # Dashboard, setup, controls and history
    └── games/            # Shared and minigame-specific styles
supabase/                 # Versioned PostgreSQL migrations and game rules
docs/                     # Detailed gameplay documentation
```

The phone and TV components for each minigame live in the same feature folder. SCSS partials follow a similar structure, with shared foundations loaded before feature styles and reduced-motion preferences loaded last.

## Run the project

### Local development

```bash
npm ci
npm run dev
```

### Configure your own Supabase project

1. Create a Supabase project and enable anonymous sign-ins in Authentication.
2. Run the SQL migrations in the [supabase/](supabase/) directory in numerical order, from 001 through 022.
3. Copy [.env.example](.env.example) to `.env.local` and fill in the project URL and publishable key. Set `VITE_PUBLIC_GAME_URL` to your deployment's HTTPS address for mobile invitations.
4. Restart the Vite development server.

A production build can be generated with `npm run build`, and the code can be checked using `npm run lint`.

### Try the game

1. Open `/host`, configure a room and take the host selfie.
2. Open the TV presentation in a separate browser window. Share that window with the TV.
3. Advance to the lounge and ask guests to scan the QR code. Mobile camera access requires HTTPS.
4. Number the physical gifts, confirm the guests and select any participants who will receive separate gifts at the end.
5. Draw the gifts and start the game. Use the host dashboard to advance the roulette, manage the quiz results and recover a disconnected player.

For a presentation-only preview, open `/room/preview` and press **1**, **2** or **3** to switch between the attention screen, emergency letter and lounge. In a live TV window, press **M** to toggle the game's music and sound effects.

## Artwork

The Christmas lounge and characters were developed through AI-assisted art generation under my visual direction. The quiz artwork uses a cropped photograph of *Abaporu* (1928), by Tarsila do Amaral.

- [Abaporu en el MALBA.jpg](https://commons.wikimedia.org/wiki/File:Abaporu_en_el_MALBA.jpg), photo by Archer2025, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- [MALBA collection — Abaporu](https://coleccion.malba.org.ar/Detail/objects/201).

---

**Designed for a night of Christmas chaos, built as a hands-on learning experience.**
