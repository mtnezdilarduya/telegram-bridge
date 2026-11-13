#!/bin/bash
# despliega.sh — el pipeline de entrega de telegram-bridge, de una pieza y para el LXC 103.
#
# QUÉ ES DISTINTO AQUÍ: este servicio **no tiene puerto HTTP**. Es un userbot que se conecta a Telegram y
# dispara webhooks de n8n; no escucha en ninguna parte, así que la comprobación de «¿responde 200?» que usan
# los demás no sirve. Lo que sí prueba que está vivo:
#
#   1. el contenedor está `running` y no lleva reinicios encima,
#   2. lo que sirve es EL CÓDIGO DEL CLON (si no, se desplegó una imagen vieja),
#   3. sus últimos minutos de registro no tienen un fallo fatal.
#
# El punto 2 es el importante: el 13-11-2026 se midió que este LXC ya clonaba y servía justo el código del
# clon (`monitor.py` con el mismo md5), así que aquí no había nada roto — sólo faltaba la orden que lo hace
# siempre igual y lo comprueba.
#
# SE EJECUTA DENTRO DEL LXC 103, donde vive el clon y donde está Docker. Desde fuera está el lanzador
# `despliega_telegram_bridge.sh` del arnés, que entra y llama a este.
#
# Uso:
#   ./scripts/despliega.sh              despliega de verdad
#   ./scripts/despliega.sh --seco       enseña qué haría, sin tocar nada
#   ./scripts/despliega.sh --rama main  despliega otra rama (por defecto `main`)
#
# Sale 0 = desplegado y comprobado · 1 = falló y NO está desplegado · 2 = no se pudo ni empezar.
set -uo pipefail

RAM=main
SECO=0
while [ $# -gt 0 ]; do
    case "$1" in
        --seco|--dry-run) SECO=1; shift ;;
        --rama) RAM="${2:-main}"; shift 2 ;;
        -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "opción que no entiendo: $1" >&2; exit 2 ;;
    esac
done

CLON="${TELEGRAM_BRIDGE_CLON:-/root/telegram-bridge}"
SERVICIO="${TELEGRAM_BRIDGE_SERVICIO:-telegram-bridge-telegram-bridge-1}"
# Cuántos reinicios se toleran. Más de cero en un servicio con `restart: unless-stopped` significa que se
# está cayendo y levantando solo: eso no es estar sano, es estar en bucle.
REINICIOS_TOLERADOS="${TELEGRAM_BRIDGE_REINICIOS:-0}"

decir() { printf '  %s\n' "$*"; }
fallo() { printf '  ✘ %s\n' "$*" >&2; }

[ -d "$CLON" ] || { fallo "no encuentro el clon en $CLON"; exit 2; }
[ -f "$CLON/docker-compose.yml" ] || { fallo "no hay docker-compose.yml en $CLON"; exit 2; }
command -v docker >/dev/null 2>&1 || { fallo "no hay docker en esta máquina"; exit 2; }

# ── 1. El clon ──────────────────────────────────────────────────────────────────────────────────
decir "1. el clon ($CLON)"
cd "$CLON" || { fallo "no puedo entrar en $CLON"; exit 2; }

sucio=$(git status --porcelain --untracked-files=no 2>/dev/null)
if [ -n "$sucio" ]; then
    fallo "el clon tiene cambios sin comitear; no despliego encima de cambios a mano:"
    printf '%s\n' "$sucio" | sed 's/^/      /' >&2
    exit 1
fi
decir "   rama $(git rev-parse --abbrev-ref HEAD 2>/dev/null), limpio"
antes=$(git rev-parse HEAD)
decir "   está en $(git log -1 --format='%h %s' | cut -c1-86)"

# ── 2. Traer el trabajo ─────────────────────────────────────────────────────────────────────────
decir "2. git pull origin $RAM"
if [ "$SECO" = "1" ]; then
    decir "   (en seco: no hago el pull)"
else
    if ! git fetch --prune origin "$RAM" 2>&1 | sed 's/^/      /'; then
        fallo "no pude hacer fetch de origin/$RAM"
        exit 1
    fi
    if ! git merge --ff-only "origin/$RAM" 2>&1 | sed 's/^/      /'; then
        fallo "el clon no se puede avanzar sin mezclar (¿hay trabajo local?): no despliego a ciegas"
        exit 1
    fi
fi
despues=$(git rev-parse HEAD)
if [ "$antes" = "$despues" ]; then
    decir "   ya estaba al día en ${antes:0:9}"
else
    decir "   ${antes:0:9} → ${despues:0:9}"
fi

# ── 3. Reconstruir y levantar ───────────────────────────────────────────────────────────────────
decir "3. docker compose up -d --build"
if [ "$SECO" = "1" ]; then
    decir "   (en seco: no reconstruyo ni reinicio nada)"
    decir "   haría: docker compose up -d --build"
else
    if ! docker compose up -d --build 2>&1 | tail -12 | sed 's/^/      /'; then
        fallo "falló la reconstrucción y el servicio puede estar caído"
        docker compose ps 2>&1 | sed 's/^/      /' >&2
        exit 1
    fi
fi

# ── 4. Comprobar de verdad ─────────────────────────────────────────────────────────────────────
decir "4. comprobar que está vivo y sirviendo lo del clon"
if [ "$SECO" = "1" ]; then
    decir "   (en seco: no compruebo el resultado de algo que no he hecho)"
    decir ""
    decir "en seco: todo listo, no he tocado nada."
    exit 0
fi

# 4a. El contenedor, por nombre si el compose le puso uno suyo.
real="$SERVICIO"
if ! docker inspect "$real" >/dev/null 2>&1; then
    real=$(docker compose ps --format '{{.Name}}' 2>/dev/null | head -1)
fi
[ -n "$real" ] && docker inspect "$real" >/dev/null 2>&1 || {
    fallo "no encuentro el contenedor del servicio (¿se llama de otra forma?)"
    docker compose ps 2>&1 | sed 's/^/      /' >&2
    exit 1
}

# Un momento para que arranque: el userbot tiene que conectar con Telegram.
for intento in 1 2 3 4 5 6 7 8 9 10; do
    estado=$(docker inspect -f '{{.State.Status}}' "$real" 2>/dev/null)
    [ "$estado" = "running" ] && break
    sleep 2
done
[ "$estado" = "running" ] || { fallo "el contenedor no está corriendo (estado: ${estado:-no existe})"; exit 1; }
decir "   el contenedor está corriendo"

# 4b. Lo que sirve es el código del clon. Se miran DOS cosas del `diff -r`, y las dos son necesarias:
#
#     `Files X and Y differ`  → el contenedor tiene una versión DISTINTA de un fichero que sí hornea
#     `Only in <contenedor>`  → el contenedor tiene código que ya no está en el clon
#
# La primera es la que importa de verdad: tras un `git pull` lo normal es que el código CAMBIE, y una
# comprobación que sólo mire lo que sobra no lo ve. Este script tuvo ese fallo y se corrigió el 13-11-2026,
# antes de darlo por bueno: habría dado verde con la imagen vieja en el caso más corriente.
#
# Lo que NO se mira es `Only in <clon>`: aquí se hornea a propósito poco (este `Dockerfile` copia sólo
# `monitor.py`), así que `.env`, `data/`, `tests/` y el resto del repo no están dentro y es correcto.
#
# Se decide por la SALIDA y no por el código de retorno: la cadena acaba en `grep` y un grep sin
# coincidencias sale con 1, que es justo el caso bueno.
sacado="/tmp/comprueba_despliegue_$$"
rm -rf "$sacado"
if docker cp "$real:/app" "$sacado" >/dev/null 2>&1; then
    sobra=$(diff -r -q \
        --exclude=__pycache__ --exclude=data --exclude=.git --exclude=.venv \
        --exclude='*.pyc' --exclude='*.session' --exclude=node_modules \
        "$sacado" "$CLON" 2>/dev/null | grep -E "^Files |^Only in $sacado" || true)
    rm -rf "$sacado"
    if [ -n "$sobra" ]; then
        fallo "el contenedor tiene código que ya no está en el clon (imagen vieja):"
        printf '%s\n' "$sobra" | sed 's/^/      /' >&2
        exit 1
    fi
    decir "   no le sobra código viejo al contenedor"
else
    fallo "no pude sacar el código del contenedor para compararlo; no afirmo que esté bien"
    exit 1
fi

# 4c. Sin bucle de reinicios. `restart: unless-stopped` esconde un servicio que se cae: vuelve solo y el
# estado sigue diciendo «running». Lo que lo delata es el contador de reinicios.
reinicios=$(docker inspect -f '{{.RestartCount}}' "$real" 2>/dev/null)
case "$reinicios" in
    ''|*[!0-9]*) fallo "no pude leer los reinicios del contenedor"; exit 1 ;;
esac
if [ "$reinicios" -gt "$REINICIOS_TOLERADOS" ]; then
    fallo "el contenedor se ha reiniciado $reinicios veces: se está cayendo y levantando solo"
    docker logs --tail 20 "$real" 2>&1 | sed 's/^/      /' >&2
    exit 1
fi
decir "   sin reinicios ($reinicios)"

# 4d. Y que su registro no tenga un fallo fatal. Aquí no hay puerto que preguntar, así que la prueba de vida
# es lo que el propio servicio cuenta al conectarse.
reciente=$(docker logs --since 5m "$real" 2>&1 | tail -40)
if printf '%s' "$reciente" | grep -qiE "traceback|critical|fatal|connectionerror|could not connect"; then
    fallo "el registro reciente tiene un fallo; el servicio puede estar corriendo pero sin hacer su trabajo:"
    printf '%s\n' "$reciente" | grep -iE "traceback|critical|fatal|connectionerror|could not connect" | tail -5 | sed 's/^/      /' >&2
    exit 1
fi
decir "   el registro de los últimos 5 min está limpio"

decir ""
decir "desplegado: $(git log -1 --format='%h %s' | cut -c1-78)"
exit 0
