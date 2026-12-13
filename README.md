# telegram-bridge

> ⚠️ **ALPHA — EXPERIMENTAL SOFTWARE**
>
> This project is in early development and is shared for personal use and learning purposes only.
> It is not production-ready. Use it at your own risk. No support or guarantees are provided.

A lightweight Telegram userbot that listens for incoming messages on a personal account and triggers n8n webhooks when specific patterns are matched.

Designed to run as a Docker container on the same host as a self-hosted n8n instance (e.g. a Proxmox LXC), calling n8n webhooks over the local network.

## How it works

- Runs as a Docker container
- Uses [Telethon](https://github.com/LonamiWebs/Telethon) (MTProto) to listen to your **personal** Telegram account — not a bot token
- When an incoming message matches any of the configured `TARGET_PATTERNS`, POSTs to `N8N_WEBHOOK_URL`
- Optionally filters by sender ID (`FACILITY_BOT_ID`) to avoid false positives

## Requirements

- Docker + Docker Compose
- A Telegram account
- Telegram API credentials from [my.telegram.org](https://my.telegram.org)

## Setup

### 1. Clone the repo

```bash
git clone https://github.com/mtnezdilarduya/telegram-bridge.git
cd telegram-bridge
```

### 2. Telegram API credentials

Go to [my.telegram.org](https://my.telegram.org) → API development tools → create an app.
Copy your `App api_id` and `App api_hash`.

### 3. Configure environment

```bash
cp .env.example .env
# fill in TG_API_ID, TG_API_HASH and N8N_WEBHOOK_URL
```

### 4. Build

```bash
docker compose build
```

### 5. First-time authentication (interactive, only once)

```bash
docker compose run --rm telegram-bridge
# enter your phone number (with country code, e.g. +34612345678)
# then the verification code Telegram sends you
# press Ctrl+C once you see "Escuchando mensajes..."
```

The session is saved to `./data/session.session` and reused automatically on every subsequent start.

### 6. Run

```bash
docker compose up -d
```

## Configuration

| Variable | Required | Description |
|---|---|---|
| `TG_API_ID` | yes | Telegram API ID from my.telegram.org |
| `TG_API_HASH` | yes | Telegram API Hash from my.telegram.org |
| `N8N_WEBHOOK_URL` | yes | Full URL of the n8n webhook to trigger |
| `FACILITY_BOT_ID` | no | Numeric Telegram ID of the expected sender. Forward a message from them to @userinfobot to get it. Leave empty to match any sender. |
| `TT_TARGETS` | no | Which training slot triggers the webhook, as JSON on one line. Empty = the defaults inside `monitor.py`. |

## Customising the trigger

The slot you are chasing lives in **one place**: `TT_TARGETS` in `.env` (or
`DEFAULT_TARGET_PATTERNS` in `monitor.py` if you prefer it in code). It is a list of
groups of phrases. A message triggers the webhook if it matches **any** group (OR), and
within a group **all** phrases must be present (AND) — that way you can support several
message formats at once.

```bash
# .env  — Sunday 20:00
TT_TARGETS='[["plazas libres","Domingo","20:00 a 22:00"]]'

# several formats at once
TT_TARGETS='[["plazas libres","Domingo","20:00 a 22:00"],["plazas libres","Domingo","20:00"]]'
```

Pick phrases that are stable across notifications (avoid dates or other values that change
each time) and that uniquely identify the slot. After editing `.env`:

```bash
docker compose up -d --force-recreate   # el contenedor lee el .env al arrancar
docker compose logs --tail=20           # debe decir: TT_TARGETS cargado del entorno: N grupo(s)
```

## Project structure

```
telegram-bridge/
├── monitor.py          # Telethon listener
├── Dockerfile
├── docker-compose.yml
├── requirements.txt
├── .env.example
└── data/               # gitignored — session file lives here
```
