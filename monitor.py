"""
Monitor de mensajes de Telegram.
Detecta cuando el bot de fuencarraltm.es avisa de plaza libre
y dispara el webhook de n8n para lanzar la reserva automática.

Primera ejecución: pide número de teléfono y código de verificación.
El token de sesión queda guardado en session.session para siempre.
"""

import asyncio
import json
import logging
import os

import aiohttp
from dotenv import load_dotenv
from telethon import TelegramClient, events

load_dotenv()

logging.basicConfig(
    format="%(asctime)s [%(levelname)s] %(message)s",
    level=logging.INFO,
)
log = logging.getLogger(__name__)

API_ID           = int(os.environ["TG_API_ID"])
API_HASH         = os.environ["TG_API_HASH"]
N8N_WEBHOOK_URL  = os.environ["N8N_WEBHOOK_URL"]
FACILITY_BOT_ID  = int(os.environ.get("FACILITY_BOT_ID") or "0")  # 0 = sin filtro de remitente

# Patrones por defecto: el turno al que nos apuntamos. Se pueden sobreescribir
# desde el .env con TT_TARGETS='[[...],[...]]' (JSON), sin tocar este fichero.
DEFAULT_TARGET_PATTERNS = [
    # Mensaje del bot cuando se libera una plaza (formato nuevo "fuencabot":
    # "Domingo", la franja horaria y "plazas libres" van en líneas distintas,
    # y se omiten la fecha y la instalación porque cambian).
    [
        "plazas libres",
        "Domingo",
        "20:00 a 22:00",
    ],
]


def cargar_patrones():
    """TT_TARGETS del entorno (JSON) o los de por defecto.

    Mismo formato: lista de grupos; un mensaje dispara si casa CUALQUIER grupo
    (OR) y dentro del grupo deben aparecer TODAS las frases (AND).
    """
    crudo = os.environ.get("TT_TARGETS", "").strip()
    if not crudo:
        return DEFAULT_TARGET_PATTERNS
    try:
        grupos = json.loads(crudo)
        if not isinstance(grupos, list) or not grupos:
            raise ValueError("TT_TARGETS debe ser una lista de listas no vacía")
        for grupo in grupos:
            if not isinstance(grupo, list) or not all(isinstance(f, str) and f for f in grupo):
                raise ValueError("cada grupo de TT_TARGETS debe ser una lista de frases no vacías")
        log.info("TT_TARGETS cargado del entorno: %d grupo(s)", len(grupos))
        return grupos
    except Exception as exc:  # noqa: BLE001
        log.error("TT_TARGETS no vale (%s); uso los patrones por defecto", exc)
        return DEFAULT_TARGET_PATTERNS


TARGET_PATTERNS = cargar_patrones()

# Chats donde se aceptan los avisos (ids separados por comas). Vacío = cualquier
# chat, que es peligroso: un mensaje humano que mencione las mismas frases
# (p. ej. hablando del turno en otro grupo) dispararía una reserva de verdad.
TT_CHATS = [
    int(x) for x in os.environ.get("TT_CHATS", "").replace(" ", "").split(",") if x
]

client = TelegramClient("/data/session", API_ID, API_HASH)


def grupo_que_casa(text: str):
    """Devuelve el grupo de TARGET_PATTERNS que casa con el mensaje, o None."""
    for group in TARGET_PATTERNS:
        if all(phrase in text for phrase in group):
            return group
    return None


def matches_target(text: str) -> bool:
    return grupo_que_casa(text) is not None


@client.on(events.NewMessage(incoming=True))
async def handler(event):
    text = event.message.message or ""
    grupo = grupo_que_casa(text)
    if grupo is None:
        return

    if TT_CHATS and event.chat_id not in TT_CHATS:
        log.debug("Ignorado: chat %s fuera de TT_CHATS", event.chat_id)
        return

    if FACILITY_BOT_ID and event.sender_id != FACILITY_BOT_ID:
        log.info("Mensaje coincide pero remitente %s != %s esperado", event.sender_id, FACILITY_BOT_ID)
        return

    log.info("¡Plaza libre detectada! Disparando webhook de n8n... (chat %s, remitente %s, grupo %s)",
             event.chat_id, event.sender_id, grupo)
    try:
        async with aiohttp.ClientSession() as session:
            async with session.post(N8N_WEBHOOK_URL, json={
                "source": "telegram_monitor",
                "turno": grupo,
                "text": text,
            }) as resp:
                log.info("n8n respondió con status %s", resp.status)
    except Exception as exc:
        log.error("Error al llamar al webhook: %s", exc)


async def main():
    await client.start()
    me = await client.get_me()
    log.info("Sesión iniciada como @%s. Escuchando mensajes...", me.username or me.id)
    await client.run_until_disconnected()


if __name__ == "__main__":
    asyncio.run(main())
