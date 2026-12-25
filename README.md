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