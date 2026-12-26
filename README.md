# Relay

A minimalist, local-first chat interface for AI models. One input, a scrolling
conversation canvas, and a quiet side rail that shows the model thinking,
its meters, and where it's running — nothing else.

No accounts. No cloud. Your conversations live in your browser, your models
run on your machine.

## Run it

Relay is a static site — any HTTP server works:

```sh
python3 -m http.server 8321 --bind 127.0.0.1
```

Then open <http://127.0.0.1:8321/>.

## Connect a model

Relay auto-detects local servers on launch:

- **Ollama** — `http://localhost:11434`
- **LM Studio** — `http://localhost:1234`

Picking a model connects you instantly. No server detected? Relay runs in
demo mode with canned replies until you point it at any OpenAI-compatible
endpoint in **Settings**.

## What you get

- **Chat tabs** — every conversation is a tab; history is one dropdown away
- **Live thinking feed** — reasoning models stream their thoughts into the
  side rail as they work; past turns keep theirs, one click to revisit
- **Dynamic island** — a floating status bubble that tracks the run:
  connecting → thinking → streaming → done, with live token count and speed
- **Run telemetry** — tokens/sec, time to first token, prompt read speed,
  reasoning tokens, ms/token — plus the model's memory footprint and
  keep-alive countdown from Ollama
- **Model switcher** — click the model name in the rail to switch models,
  with quantization and size for every model on disk
- **Markdown rendering** — headings, code fences, tables, lists; a hand-written
  renderer with zero dependencies
- **Stop generation** — the send arrow becomes a stop control mid-reply;
  whatever streamed in is kept
- **Light & dark themes**, hairline scrollbars, and a design that stays out
  of the way

## Mac and iPhone apps

`apple/` holds the native version: a Mac app with two modes, and an iPhone
companion.

- **Chat** talks straight to Ollama, LM Studio or any OpenAI-compatible server
- **Code** is an agent that reads, edits and runs things in a folder you pick.
  It is powered by an unmodified [OpenCode](https://github.com/anomalyco/opencode)
  engine bundled in the app, and asks before it changes anything
- Type **/** for commands: `/compact`, `/model`, `/remember`, `/find` and more in
  Chat; `/plan`, `/review`, `/test`, `/undo` and OpenCode's own in Code
- **Steer while it works.** Type at any time: a message can go in now or wait
  until it is done. Option-Return picks the other one. Waiting messages can be
  sent early, edited or removed, and nothing goes by itself after you press Stop
- **Live cards** show tables of numbers as charts, task lists you can tick off,
  edits, running commands with their output, test results and the run so far
- **A browser beside the conversation** that you and the agent share. It can open
  a page, read it, click, type and see its errors. It asks first, one site at a
  time, and can't wander to another. Each session's browser is apart from Safari
  and forgets its sign-ins when the tab closes. Take over whenever you like
- **Local sites open by themselves.** When the agent starts a server on your Mac,
  its page appears in the preview once it answers. It never replaces a page you
  have open, and a preview you closed stays closed
- **Test runs in the browser.** Type `/try signing up works on desktop and phone`
  and the agent writes a short list of checks, tries each one on your site while
  you watch, and shows what passed and failed with a picture of every step. You
  allow the site once per run. "Fix this" changes the code and runs them again
- **Long commands** such as training, builds and downloads show a progress bar,
  the time left, and the latest loss and accuracy. The chat box keeps them in
  view after the agent has moved on, even if the output goes through `tail`, on the phone too, and you can stop one there
- **One calm place.** The left side of a session is only the conversation, with
  finished steps folded into one line. What is running, what needs your OK and
  what is lined up next all sit in the chat box on the right
- **Long chats** are sent whole until they near what the model can hold, then the
  older part is summarised. You can read the summary; nothing is deleted
- **Accept edits** lets it change files in the folder without asking. Files it
  only reaches through a link, `.env` files, `.git` and OpenCode's own settings
  still ask, and so does every command
- **Server keys** stay in Relay. The code engine reaches a server that needs a key
  through Relay, so commands the agent runs can't read it
- **Undo** takes back an agent's last request and the files it changed, in folders
  that use git. Without git only the conversation goes back
- **Quick Ask** answers a question from any app: press Control-Option-R or use the
  menu bar
- **System Health** shows what's running. A new engine is downloaded beside the
  current one, verified, and tried on a copy of your data. You see the effect
  first, then switch, and can go back
- **iPhone** pairs by QR code over an encrypted direct link. The Mac does the
  work; the phone follows along, sends messages, and approves or denies edits
  or lets a session accept them. Rename, pin, delete, edit, export, `/` commands
  and a chat's instructions work from the phone too, once both apps are updated.
  In a code session on the Mac you can also watch the agent's browser, take it
  over by touch, and go through the pictures of a test run

Needs an Apple silicon Mac on macOS 15 (iPhone on iOS 18), Xcode, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
apple/scripts/fetch-engine.sh   # OpenCode, checked against a pinned checksum
apple/scripts/make-dmg.sh       # apple/build/Relay-1.0.1.dmg
```

GitHub builds the same installer. To publish a new version, change
`MARKETING_VERSION` in `apple/project.yml` and push a matching tag, such as
`v1.0.2`. Ready-made installers are under
[Releases](https://github.com/SentinalResearch/Relay/releases).

To work on it, run `xcodegen` in `apple/` and open `Relay.xcodeproj`. Tests:
`swift test` in `apple/RelayKit` (the update tests need engines 2.6.6 and 2.6.7
in `apple/build/engines`).

## Files

```
index.html     landing page
chat.html      the chat app
style.css      design system (light + dark)
app.js         chat engine, streaming, telemetry, tabs
markdown.js    dependency-free markdown renderer
```

## State

Everything is stored locally in `localStorage` (`relay.settings`,
`relay.convos`, `relay.tabs`, `relay-theme`). Clearing site data clears
Relay — by design.

## Requirements

- A modern browser (Safari, Chrome, Firefox)
- [Ollama](https://ollama.com) or [LM Studio](https://lmstudio.ai) for real
  models — optional

## License

[MIT](LICENSE). The Mac app includes the OpenCode engine, which has its own
[MIT license](apple/THIRD_PARTY_NOTICES.txt).
