# room0 in Godot

Turning room0 from a browser scene into a desktop game: a place a remote team
can work from all day and play in when they get bored. A first office runs, alone
or with several people on a Gliph server (see "Built so far"); the Gliph app does
not open it yet. Decisions are settled one item at a time and dated below.

## Decisions

### 2026-12-16: the engine is Godot 4.8, desktop only

room0 becomes a native Godot window on macOS, Windows and Linux, using the
Forward+ renderer. There is no browser export.

- **Why not Wicked Engine:** no browser or Android support, and the game would
  be written in C++. Godot already contains Jolt (`modules/jolt_physics`) and
  Recast (`modules/navigation_3d`), and Terrain3D, godot_voxel and Effekseer
  all ship Godot 4 add-ons with desktop builds.
- **Why not the browser too:** Godot's web export only has the Compatibility
  renderer (WebGL 2), and godot_voxel ships no ready-made web build.
- **What this costs:** people who use Gliph in a browser lose room0 when the
  Three.js version is removed. The front page, `docs/features.md` and
  `docs/room0.md` say "web and desktop" today and change at that point.
- **It is a separate window.** LibGodot's support for embedding in another
  app's window is still open work upstream.

### 2026-12-16: physics is Jolt, and the last person to touch an object simulates it

Today's ownership rule stays: whoever touched an object last runs its physics
and streams it. No host player and no game server. The server still simulates
nothing, but it has to remember where things are (below).

- **The wire grows.** Today `y` on the wire is the floor's second axis, there is
  no height at all, and a peer's height is worked out from the terrain. Objects
  gain height, rotation, spin and vertical speed; avatars gain height, vertical
  speed and what they sit on or ride in. Axes are Godot's: y is up, metres.
  `docs/protocol.md`, `server/room.go` and the game change in one commit; the
  Three.js room keeps its own frames until it is removed.
- **Today's rule does not settle.** Each side gives up ownership when it sees the
  other's frame and ignores its own echo, so both can think the other has the
  ball. Frames can be dropped, so two people can keep different resting places,
  and a newcomer is told only about objects in motion or in someone's hands.
- **So the server keeps a small record per object,** in memory: claim number,
  owning session, holder, update number, last state. It gives out claim numbers
  in order, accepts updates from the current owner only and only newer ones, and
  tells everyone the result, the owner included.
  - Holding and simulating are separate: after a throw nobody holds the ball and
    the thrower still simulates it. A client can hold only as itself.
  - A newcomer gets all records when joining, and walking into a place refreshes
    its records, so peers replay nothing. Anyone who finds a gap in the numbers
    asks for the records again.
  - When an owner leaves, the server frees the object and names someone else in
    that place to finish the motion. If nobody is there, it rests where it was.
  - Breaking, coming back and moving through a door are claims too, so they have
    one order.
  - A server restart or an empty room starts a new round: the records go, things
    return to their places, and frames from an older round are refused.
- **Sessions, not people:** one person on two machines is two sessions. Each has
  its own id, and one that has been silent for 45 seconds is out.
- **Traffic:** the server allows 40 room frames a second per user and sends each
  one to every member of the channel. Moving objects go in one batched frame
  with the avatar, and only to people in the same place. Who is where, with a
  rough position, still goes to everyone in the room, because visiting and the
  roster need it. The channel strip gets occupancy only. Claims,
  releases, handovers and the final resting place always arrive. Only positions
  along the way may be dropped.

### 2026-12-16: the first NPCs are the team's real agents

One character per Substrate project linked to the channel. It types at a desk
while the agent works and raises a hand when the agent is blocked. Walking is
Godot's navigation (Recast). Scripted filler characters are out for now.

- **Talking to one** posts `@<handle> text` in the channel, which Substrate
  already delivers. Its approval rules stay as they are.
- **To build in Substrate:** push agent status over the plugin connection.
  Today Gliph only learns it when someone types `/substrate status`.
- **Questions are for everyone in the channel** (changed the same day; the first
  decision was owner only). Substrate posts an agent's question there already,
  cut to 400 characters, and the character shows that same line. A question can
  hold code or paths, so linking a project shares those with the channel.
  Status carries the project and one word (working, blocked, idle, offline) and
  nothing else.
- **Before any NPC ships, in Substrate:** tests that guests' messages wait for
  approval with the agent busy and idle, except where the owner turned on auto
  relay. Plugins also receive the sender's user id, so owners are not recognised
  by nickname, and the event id, so a repeated event is not acted on twice. A
  project's handle is unique among the projects linked to one channel.
- **Status expires.** An agent that has said nothing for two minutes shows as
  offline. Unlinking a project, or encrypting the channel, removes its NPC.
- **Limit:** Substrate cannot read encrypted channels, so no NPCs there.

### 2026-12-16: chat, whiteboards and voice are ported into the game

The player stays in the Godot window for them, with one fallback noted below. `roomCtx()` in
`web/src/client.ts` is the interface the room has to Gliph today; the game gets
the same one over a local connection to the Gliph app.

- **Chat** is a native Godot panel. Lines still go through the core, which
  encrypts them, so the keys stay out of the game.
- **This week board** is rebuilt natively over the same `/api/room/board` data.
- **Two people editing a board** no longer overwrite each other (2026-12-17, in
  both rooms). Saves carry a whole-number revision and the server refuses an
  outdated one, or one without a revision. A refused save keeps the person's
  version beside the team's and lets them choose.
  Closing waits for the save; a board that did not load is read-only.
- **Encrypted channels:** boards and voice notes are stored readable on the
  server even there, as they are now, and draw.io's page comes from its own
  site. In an encrypted channel the game says so and asks before the first edit
  or recording. The draw.io page cannot reach the game's own functions.
- **Sketch board** stays draw.io, so existing drawings open, shown in a web
  view inside the game (`doceazedo/godot_wry`). That add-on supports only X11
  on Linux, so the Linux build sets `display/display_server/driver.linuxbsd` to
  `x11` and a Wayland desktop runs it through XWayland. If the web view cannot
  start, the board opens in the Gliph app's window instead, on the same saved
  drawing. This fallback is the one case where a player leaves the game window.
  It needs the editor taken out of the Three.js room first, where it lives now.
  Without WebKitGTK the Gliph app cannot run either, so it covers a missing
  XWayland and add-on faults only. Neither path has been tried yet.
- **Voice, changed on 2026-12-17:** live voice and voice notes run in the Gliph
  app, with the code the browser room already has, instead of in Godot. The app
  has the echo canceller, the microphone permission, the relays and a player for
  every existing note. The game sends who is in the voice and where they stand,
  and shows it. So two-voip, webrtc-native, the converter and the game's own
  microphone permission are not needed. The three points below that describe
  them are the earlier plan. Two games with two browsers and a simulated
  microphone hear each other; laptop speakers are still to be tried.
- **Voice in every place, 2026-12-26:** the office, the garden and the terminal
  had no live voice. Waseem asked for it everywhere, so the rule is gone from
  the game, the server and the browser room. The voice-note walls stay.
- **No start without the app, 2026-12-26:** the game closes with a message when
  it is started without the Gliph app. `bin/room0` sets `ROOM0_DEBUG` for work
  on the game and for the checks.
- **Voice, the earlier plan.** Godot's WebRTC carries data channels and no audio
  tracks, so the plan is Opus packets (`goatchurchprime/two-voip-godot-4`) over
  data channels (`godotengine/webrtc-native`), played from each avatar's
  position. Same mesh as now. Packets are unordered and never resent, with a
  small jitter buffer on the receiving side. Opus fills short gaps. The echo
  canceller is fed the mixed sound the game plays, effects included.
- **Signalling** goes to every channel member today. It goes only to the person
  it is addressed to, when both have joined the voice of the same place. Anything
  else is refused, and leaving or being removed ends the call at once.
- **All day:** relay credentials last 12 hours and the client keeps them for as
  long as it runs, so the app fetches new ones before they expire and hands
  them to the running game, which reconnects with them. Whether the relay copes
  with people who need it all day has to be measured.
- **Echo:** the browser cancels it for us today. two-voip contains WebRTC's echo
  canceller (`TwoVoipWebRTCConditioner`). Still to be tried on laptop speakers.
- **The voice-note wall** needs recording and playback in the game as well.
  Existing notes are WebM or MP4, which Godot cannot play, so the app converts
  them. The game needs its own microphone permission on macOS.

### 2026-12-16: destruction lives in a demolition yard

A separate outdoor area, dug and blasted with `Zylann/godot_voxel`, saved per
channel and reset weekly. In the office only small props (mugs, plants, glass)
break, into pre-made pieces, and they come back. Walls and furniture do not.

- **Sync:** the library's own multiplayer needs an authoritative game server,
  which the physics decision rules out. Clients send the blast itself (place,
  size) and every machine carves the same hole.
- **To build in the server:** a stored list of blasts per channel, replayed to
  whoever joins and cleared weekly. Nothing about objects is stored today.
- **Same hole everywhere:** the server numbers each blast within its week, and
  positions and sizes are rounded to fixed steps. The list is tied to a version
  of the base ground. godot_voxel can refuse an edit on ground that has not
  loaded, so a blast waits until it has. A repeated number is ignored, a missing
  one is asked for again, and the weekly reset starts a new list that refuses
  blasts meant for the old one. Spawn and exits cannot be dug.
- **A cap on blasts per week,** so joining stays quick. The number comes from
  measuring the replay.
- `yard` joins `roomIDs` in `server/room.go`; chat said there is refused now.

### 2026-12-16: the outdoor places stay separate

Garden, beach, open sea, dunes and campfire are each their own place behind a
door, rebuilt with Terrain3D and released one at a time. The demolition yard is a
new one, on voxel ground. The space deck and the terminal exist too, and are
modelled scenes with no terrain. The terminal is a quiet place whose voice-note
wall the server refuses today; it joins `roomAreas`.
Each can have its own weather and time of day. One connected island was
considered and declined.

- Interiors are modelled buildings; Terrain3D does not do them.
- The demolition yard is voxel ground. Terrain3D can change height and cut holes
  while running, but not dig tunnels or overhangs.
- **Still open:** whether each place is one hand-made map for everyone or keeps
  varying per channel, as the generated worlds do today.

### 2026-12-16: effects are made in Effekseer

All effects come from Effekseer, played by `effekseer/EffekseerForGodot4`.
First set: landing dust, breaking props, blasts, emotes, an agent finishing.
Starting with Godot's own particles was considered and declined.

- The plugin's last release (1.80.5.1, July 2026) predates Godot 4.8. It runs
  there on macOS, with the fog fault below. Windows and Linux are unchecked.
- **Watch:** its open issue 11, effects breaking up near shadow-casting
  spotlights, reported on the Compatibility renderer.

### 2026-12-16: the look is realistic

Lifelike rooms, nature and people. A stylised look was recommended, as more
forgiving and less work, and declined.

- Material Maker makes surfaces, not models. It exports from the command line,
  so its materials can be built by script. Scanned CC0 materials (Poly Haven)
  cover common wood, stone and fabric.
- The 15 models in `web/public/room0/models` are low-poly with everything but
  the base colour stripped (`web/scripts/shrink-glb.mjs`). They are stand-ins
  at most; realistic ones have to be sourced.
- **Biggest risk:** people. Realistic characters need faces, clothes and natural
  movement, and no tool on the list provides them. The options are compared
  under "Where the characters come from".

### 2026-12-16: the people are MetaHumans

About 12 finished people, each with a few outfits, imported with GoDNA Pro.
People pick one, and nobody builds a face in the game. One character is made and
measured first (see "The first playable"); if it looks wrong or runs slowly, the
choice is looked at again before anything is built around it.

## Built so far

### 2026-12-17: one office, one player, stand-in people

`room0/` holds the game, `bin/room0` starts it. It has the quiet office: three
desks, a sitting corner, a sample board and a view. You walk, run, sit, stand
up, type at a desk, wave, cheer, dance, and pick up, carry and throw a ball.

- **The people are stand-ins** from Microsoft Rocketbox (MIT), because the
  Windows PC that makes the MetaHumans was out of use that day. The choice for
  MetaHumans stands. Rocketbox faces have the same 52 ARKit shapes, so the face
  code carries over. The skeleton differs: the movements have to be retargeted
  and the bone names in `hands.gd` and `person.gd` replaced.
- **Hands are placed by the game,** not by a recorded movement: on the keys, round
  the ball, through a throw.
- **Rocketbox also solves part of "Animations".** Its 471 movements are MIT, so
  they may be published, unlike Mixamo's.
- **Models are fetched, not committed** (`room0/fetch-assets.py`).
- **Measured** on an M5 Max at 1080p: ten people run at the screen's 120 fps, 6.4 ms
  of graphics time a frame and 1.8 GB of graphics memory. That says nothing yet
  about MetaHumans, which are far heavier, or about a slower laptop.
- `bin/room0 --test` walks, sits, types, throws and checks the result.
- **The other people in it are extras** to judge a busy room by. The decision
  against scripted filler characters stands, so they go when colleagues arrive.
- **Missing:** chat, voice, the real board, recorded sound (steps, keys and
  bounces are made from noise), the Gliph app connection, a signed build.

### 2026-12-17: several people in one office

`server/game.go` and `room0/net.gd`; the wire is in `docs/protocol.md`, "Room in
the game". People see each other walk, sit, type, wave, carry and throw, and a
chair or ball two people reach for at once goes to one of them.
`bin/room0 --two` opens two windows on a throwaway server.

- **It follows the physics decision above,** with one number where that has two:
  a thing's claim number is the place's event count at that moment. Updates need
  no number of their own, because one socket delivers in order. There is no round
  number either: a frame counts only for a session in the room, and every
  session is new after a restart.
- **The server knows each place's objects by name** (`gameMaps`), so a new
  object in the room goes there first.
- **Checked** by `bin/room0 --test-two`: whole rooms on a real server, 100 ms
  delay. Two people who grab or kick at once agree after about 0.13 s. It also
  loses three in ten messages, kills a game with the ball in the air, brings in
  a third person late and restarts the server; everyone agrees again each time.
- **Not yet:** who is where for the whole channel, the channel's
  live strip, and people in the browser room. A person types in peace only when
  seated colleagues cannot be hit, which is still to do.
- **Sign-in is a stopgap:** the game takes a token from its environment
  (`ROOM0_URL`, `ROOM0_TOKEN`, `ROOM0_CHANNEL`). The app takes that over.

### 2026-12-17: garden, beach and campfire

Three places outside, each behind a door: office to garden and beach, garden to
campfire (`room0/outdoors.gd`). `bin/room0 --place garden` goes straight to one,
and with `--shots DIR` takes pictures of it.

- **Ground is Terrain3D**, 256 by 256 metres, made by a function of x and z when
  the place opens. Nothing is stored, and it is the same for everyone.
- **Far away is a photo** (Poly Haven sky); the sun is put where it is in the photo.
- **Trees are scans made lighter.** A scanned tree has up to 5 million triangles.
  `room0/slim-plants.py` keeps a share of the leaves, makes those bigger, and
  thins the wood. This runs in Blender, once, when the models are fetched.
- **Grass, water and flames are shaders.** The ball floats and drifts ashore.
- Going through a door takes about 1.5 seconds. People in one place neither see
  nor hear those in another. What you hold stays behind for now.
- M5 Max at 1080p, ten people: garden 76, beach 120, campfire 69 frames a second.
  Not measured on a smaller Mac or on Windows.

Not as decided: the fire and its sparks are a shader and Godot's own particles,
because there are no Effekseer effects for them yet. Sea, wind and fire are heard,
made from noise like the other sounds. Still to come: recordings, the open sea, the dunes, and something to do in each place
besides football.

### 2026-12-18: everything the browser room has

The game now has all ten places of the browser room: office, kitchen, lounge,
garden, campfire, beach, open sea, dunes, space deck and terminal
(`room0/indoors.gd`, `room0/worlds.gd`). The office has doors to the garden, the
beach, the kitchen, the lounge and the terminal; the others hang off those.

- **Boat and buggy** (`room0/vehicle.gd`). The first seat drives, the others ride
  along. The server gives a vehicle only to the person in its first seat.
- **Also ported:** the garden fountain, the tree to climb, the beach loungers, the
  lounge TV (opens in the browser), the sketch board on the office wall, emotes,
  jumping, the choice of character, voice, voice notes, whiteboards and chat.
- **The terminal shows the channel.** Its panels carry the last lines said.
- The office light follows the clock of the computer.
- **The lighthouse has stairs.** E at its door takes you to the gallery, and E up there
  back down. A boat lets you off at its round floor as well as at a jetty.
- Every place has a ball. At sea it floats.
- **A door opens before you go through.** The leaf swings open, the picture fades to a
  loading line, and in the new place the door behind you falls shut.
- **The 3D picture is at most 1440 lines high**, scaled up to the window (MetalFX on a Mac).
  A window that fills a 5K screen went from 30 to 40 ms a frame to 16 to 20 ms.
- M5 Max at 1080p, ten people: 120 frames a second in each of the six new places.

Still different from the browser room: people in the game and people in the
browser do not see each other. They share the chat, the boards, the voice notes
and the strip. A signed download of the game does not exist yet, so `/room0`
opens the game only after `bin/room0 --install`.

## Proposed, not decided

- Loose items move freely; desks, chairs and boards return to their place when
  the room empties.
- Small debris is simulated on each machine and never synced.
- The Gliph app keeps the login, the token, the keys and the socket. The game
  reaches them only through the interface below.
- The game downloads on the first `/room0`, so the engine does not ship with
  every fix to the desktop app. Each build is signed and checked before it
  starts. An update is unpacked beside the old one, swapped in whole, and the
  old one stays until the new one has run, so a bad build can be taken back.
- The server deploys before new builds reach anyone, so game, app and server
  compare versions when joining. The wire, the app's interface and the content
  have their own numbers. A game that is too old asks for its update and does
  not join.
- The repository is public, and bought characters, animations and GoDNA may not
  be published as files. Game code lives here; licensed files live in a private
  repository and ship only inside the official download. A self-hosted server
  needs none of them. Building from source gives a game that works with free
  MakeHuman figures and animations, of the same size and with the same ids, so
  both kinds can meet in one room.
- One room reaches the target look before the other nine are ported.

## The app-to-game interface

Built on 2026-12-17: `web/src/room/game.ts`, `desktop/src-tauri/src/room0.rs` and
`room0/link.gd`, checked by `bin/room0 --test-link`. It differs from the proposal
below in one thing. The game opens its own socket for `game.*` frames with a
ticket for one channel (`docs/protocol.md`), so movement does not pass through
the app. The sketch board opens in the app's window.

`/room0` opens the game when this computer has it, otherwise the browser room.
Today that is only after `bin/room0 --install` in a checkout: there is no signed
build to download yet.

The game is opened for one server, account and channel, and the app answers for
that channel only. Most calls below have a counterpart in `roomCtx()` or
`room.ts`, but some of those follow the conversation that is open in Gliph. With two
windows that would post a line in the wrong channel, so the core gets versions
of say, quiet and commands that name their channel. They leave the reply someone
is writing in Gliph alone.

| the game needs | app to game | game to app |
|---|---|---|
| start | session id, channel id and name, own user, members, ICE servers, and new ICE servers when they change | ready, closed |
| presence, objects, emotes, voice signalling | `room.event` frames | `room.join`, `room.send`, `room.leave` |
| chat | the channel's recent lines, decrypted, then each change | say (text, sub-room); the core encrypts and sends |
| quiet | the quiet flag | on, off |
| invites | the people and channels that can be invited | invite one of them; the app posts it |
| boards (`tasks`, `drawing`) | the saved document, or an error | load, save |
| voice-note wall | the list, audio bytes, new and deleted notes | list, upload, fetch audio, delete |
| sketch board fallback | | open this board in the app |

- The app makes the HTTP calls itself, so the token never reaches the game, and
  it refuses any call for another channel. Voice notes are fetched by id, so it
  checks the note's channel too. There is no general "send a frame" or "call
  this path". Invites are the one thing that posts elsewhere, so the app offers
  only people and channels this account can already write to.
- **NPCs** need a row here once Substrate pushes status: a snapshot, then each
  change, and nothing in an encrypted channel.
- **The app watches the game.** If the game quits or crashes, the app leaves the
  room for it and ends its calls. Logging out, being removed from the channel or
  switching server closes it. A lost connection or a sleeping laptop rejoins as
  a new session.
- **What the game does see:** the decrypted text of this channel's recent lines,
  because it draws them. It keeps them in memory only and writes none to disk
  or to its log.
- The connection is a private pipe the game inherits when the app starts it, so
  there is no port for another program to find. If the game cannot use one on
  some platform, it is a local socket with a one-time secret, never passed on
  the command line.

## Where the characters come from

Checked 2026-12-16. Epic's full licence would not load, so its row rests on the FAQ.

| source | licence for a Godot game | cost | fit |
|---|---|---|---|
| **MetaHuman**, imported with GoDNA Pro | any engine, no royalties (Epic's FAQ) | free under a yearly revenue limit, seat licences above it; GoDNA Pro from $22.50 per team | most realistic; 52 face shapes; hair, skin and eye shaders |
| **Character Creator 5**, imported with GoDNA Pro | allowed and royalty-free, but files must not be extractable from the game; letting players shape or mix looks needs an Enterprise deal | $299 | realistic; needs no Unreal |
| **MakeHuman / MPFB2** | core assets CC0, can sit in the public repository; clothes are CC0 or CC-BY per pack | free | clearly less realistic |
| **MetaPerson, Avaturn** | built from selfies that go to their servers (MetaPerson sells an offline version by quote); Avaturn keeps the rights | $800 a month each | wrong fit for a private team chat |

**Chosen:** MetaHuman with GoDNA Pro. What to know about it:

- **GoDNA is young:** one developer, beta, updated for Godot 4.8 this month. Its
  importer runs on Windows and Linux only. The Unreal exporter is listed for
  Windows; it is plain editor Python, so it may work on a Mac, untested. Making
  characters is planned on a Windows PC. The finished game runs on every
  platform, by its own account. Not tried yet.
- **Epic's licence changes often,** and its pages do not agree on the revenue
  limit for seats or on AI training. The FAQ allows work that involves AI. Read
  the binding text before buying, and make the characters with the version it
  covers.
- **To confirm:** that people who only play need no seat, and the terms of every
  outfit and animation. Signing a download does not stop anyone taking files out
  of it; Godot can encrypt its package, which needs our own export templates.
- **What changes for people:** today's character editor, where hair, clothes and
  colours mix freely, becomes a choice of finished people.
- **Animations** are a separate source. Mixamo is free inside a game, but its
  files may not be published.

## Nothing disappears silently

In room0 today and not covered above. Each is kept unless this list says
otherwise: saved position, muted ambience, played marks on voice notes, visiting
someone from the roster, typing bubbles, carrying things through doors, stealing
the ball, climbing, rowing, the TV, the fountain, lying down, running, jumping,
turning the camera, the channel strip, invites and `/3d`.

## The first playable (proposed)

First, one finished person: walking, sitting, typing, carrying and throwing in a
signed Mac build, ten of them at once, with frame time, memory and download size
measured. If that fails, the character choice changes before anything is built
around it.

Then one quiet office, two people, three desks, one board, one ball, and one
agent at the third desk, launched from the real Gliph app on a Mac. Voice is
proven apart from it in a bare scene. The agent waits for the Substrate changes
above and does not hold up the rest.

| check | passes when |
|---|---|
| right channel | switching conversations in Gliph never moves a line to another channel |
| work | two people edit the board at once and neither loses a change unseen |
| play | both hit the ball at once and agree on its place within 500 ms at 100 ms delay |
| recovery | a scripted test drops frames, joins late, restarts the server, kills the owner and opens a second session; everyone still agrees on the ball, and nobody is left behind in the room |
| all day | 60 fps at 1080p on an agreed Mac, almost no work while minimised, eight hours without growing memory |
| delivery | a signed build starts outside the editor; a damaged or outdated one is refused |

The last check is two colleagues working there for a real morning, with a short
break together, and going back to work without a restart.

Sitting at a desk means focus: others see it, and nobody can throw things at you
or start a call. That is the cheapest thing that makes the room usable for work.

Later, in this order: a small window that stays visible beside other work,
one-click visits with push-to-talk, the current task pinned to your desk, a
two-minute ball game, a shared weekly goal in the yard. The other nine places,
the yard and weather wait until this one is good.

## The source list, checked 2026-12-16

| source | status |
|---|---|
| Jolt | built into Godot, default for new projects since 4.6 |
| Recast | built into Godot |
| Effekseer | `effekseer/EffekseerForGodot4`, desktop and mobile builds |
| Terrain3D | Godot add-on, desktop supported; outdoor terrain, not interiors |
| `arendvw/voxeltools` | a Rhino/Grasshopper CAD plugin, not usable; `Zylann/godot_voxel` is the game library |
| Material Maker | makes materials and textures, not meshes |

## Compatibility check, 2026-12-16

Godot 4.8 stable, Forward+ on Metal, Apple silicon, in one throwaway scene.

- All six add-ons load together: Terrain3D 1.1.0, godot_voxel 1.7,
  EffekseerForGodot4 1.80.5.1, godot_wry 1.0.2, webrtc-native 1.2.2,
  two-voip 7.0.2.
- Terrain3D and voxel ground render side by side. A blast carved the voxel
  ground while running, and none of the 40 Jolt boxes dropped after it fell
  through the new surface.
- **Fault:** with volumetric fog on, Effekseer particles show a pale box around
  each glow. With fog off they are clean; turning off the spotlight's shadows
  makes no difference. Godot's `fog_disabled` render mode in the plugin's
  generated 3D shaders should fix it, which means patching and building the
  plugin ourselves. Not tried yet.
- **Minor:** godot_wry logs that `WebView` already has `set_visible`, a clash
  with Godot 4.8. Check hiding the sketch board.
- Not checked: frame rate (the machine was busy), audio, an actual web page in
  godot_wry, Windows, Linux, and signing the add-ons for a notarized app.
