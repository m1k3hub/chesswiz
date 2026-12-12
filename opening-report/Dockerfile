# Calabar adapter: compile the native Chesswiz/Stockfish runtime, then package
# the Python API and its migration/health entrypoint in one image.
FROM python:3.13-slim AS native-builder

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl \
    tcl8.6-dev tk8.6-dev libfreetype6-dev libsm-dev libxcursor-dev \
    libfontconfig1-dev libgdbm-dev libexpat1-dev libmpv-dev libzzip-dev \
    zlib1g-dev libxrandr-dev libxinerama-dev libgl1-mesa-dev libglu1-mesa-dev \
    libxft-dev libxss-dev \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY configure Makefile Makefile.conf Makefile.version ./
COPY src/ ./src/
COPY engines/stockfish/ ./engines/stockfish/
COPY engines/bbpPairings/ ./engines/bbpPairings/
RUN ./configure --prefix=/opt/chesswiz --exec-prefix=/opt/chesswiz
# Split native compilation into cacheable layers; a long CQL build must not
# invalidate the configure step or force a completed library tier to restart.
RUN make -C src -j"$(nproc)" recursive
RUN make -C src -j"$(nproc)" tkchesswiz
RUN make -C engines/stockfish -j"$(nproc)" build
RUN make -C engines/bbpPairings -j"$(nproc)" bbpPairings.exe

FROM python:3.13-slim

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl xvfb xauth \
    tcl8.6 tk8.6 libfreetype6 libsm6 libxcursor1 libfontconfig1 \
    libgdbm6 libexpat1 libmpv2 libzzip-0-13 zlib1g libxrandr2 libxinerama1 \
    libgl1 libglu1-mesa libxft2 libxss1 \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY opening-report/requirements.prod.txt ./
RUN pip install --no-cache-dir -r requirements.prod.txt

COPY opening-report/*.py ./
COPY opening-report/*.tcl ./
COPY opening-report/alembic.ini ./
COPY opening-report/db/ ./db/
COPY opening-report/engines/ ./engines/
COPY opening-report/scripts/ ./scripts/
COPY opening-report/data/puzzles_seed.json ./seed/puzzles_seed.json
COPY opening-report/data/puzzles_seed.json ./data/puzzles_seed.json

COPY --from=native-builder /src/src/tkchesswiz /opt/chesswiz/bin/tkchesswiz
COPY --from=native-builder /src/engines/stockfish/stockfish-chesswiz /opt/chesswiz/bin/stockfish
COPY --from=native-builder /src/engines/bbpPairings/bbpPairings.exe /opt/chesswiz/bin/bbpPairings
COPY --from=native-builder /src/engines/bbpPairings/LICENSE.txt /opt/chesswiz/share/chesswiz/licenses/bbpPairings/LICENSE.txt
COPY --from=native-builder /src/engines/bbpPairings/Apache-2.0.txt /opt/chesswiz/share/chesswiz/licenses/bbpPairings/Apache-2.0.txt
COPY --from=native-builder /src/src/data/eco.bin /opt/chesswiz/share/chesswiz/data/eco.bin

ENV TCL_INTERP=/opt/chesswiz/bin/tkchesswiz \
    TCL_BRIDGE_PATH=/app/tcl_bridge_real.tcl \
    SCIDB_ECO_PATH=/opt/chesswiz/share/chesswiz/data/eco.bin \
    STOCKFISH_PATH=/opt/chesswiz/bin/stockfish \
    BBP_PAIRINGS_PATH=/opt/chesswiz/bin/bbpPairings \
    SCIDB_AUTO_MIGRATE=1

RUN groupadd --system --gid 10001 appuser \
 && useradd --system --uid 10001 --gid appuser --create-home appuser \
 && mkdir -p /app/data /tmp/.X11-unix \
 && chmod 1777 /tmp/.X11-unix \
 && chmod +x /app/scripts/entrypoint.sh /app/scripts/migrate.py \
 && chown -R appuser:appuser /app /opt/chesswiz
VOLUME ["/app/data"]
EXPOSE 5001

USER appuser

HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:5001/api/health/ready', timeout=4)" || exit 1

ENTRYPOINT ["/app/scripts/entrypoint.sh"]
