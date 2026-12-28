# --- downloaded tools --------------------------------------------------------
# Built apart so curl, npm and their dependencies never reach the final image.
FROM debian:trixie-slim AS tools
ARG PANDOC_VERSION=3.15
ARG TYPST_VERSION=0.15.1
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl xz-utils

RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    curl -fsSL -o /tmp/pandoc.tar.gz \
        "https://github.com/jgm/pandoc/releases/download/${PANDOC_VERSION}/pandoc-${PANDOC_VERSION}-linux-${arch}.tar.gz"; \
    tar -xzf /tmp/pandoc.tar.gz -C /tmp; \
    install -m 0755 "/tmp/pandoc-${PANDOC_VERSION}/bin/pandoc" /usr/local/bin/pandoc; \
    pandoc --version | head -1

RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
        amd64) target=x86_64-unknown-linux-musl ;; \
        arm64) target=aarch64-unknown-linux-musl ;; \
        *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/typst.tar.xz \
        "https://github.com/typst/typst/releases/download/v${TYPST_VERSION}/typst-${target}.tar.xz"; \
    tar -xJf /tmp/typst.tar.xz -C /tmp; \
    install -m 0755 "/tmp/typst-${target}/typst" /usr/local/bin/typst; \
    typst --version

# --- mermaid -----------------------------------------------------------------
FROM node:24-trixie-slim AS mermaid
ARG MERMAID_CLI_VERSION=12.2.0
ARG PUPPETEER_VERSION=25.19.0
ENV PUPPETEER_SKIP_DOWNLOAD=true
WORKDIR /opt/mermaid
# npm init names the package after this directory. "mermaid" 1.0.0 is a real,
# vulnerable release, so scanners would flag it: give it a name of its own.
RUN npm init -y >/dev/null \
    && npm pkg set name=markdown-converter-diagrams private=true \
    && npm install --omit=dev \
        "@mermaid-js/mermaid-cli@${MERMAID_CLI_VERSION}" "puppeteer@${PUPPETEER_VERSION}"

# --- final image -------------------------------------------------------------
# The base tags float on purpose: a rebuild picks up their security patches.
FROM python:3.12-slim-trixie

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    PUPPETEER_CONFIG=/app/puppeteer-config.json \
    THEMES_DIR=/app/themes \
    XDG_CACHE_HOME=/tmp/cache

# WeasyPrint needs pango/cairo/gdk-pixbuf, and mermaid-cli drives chromium.
RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
        ca-certificates \
        libpango-1.0-0 \
        libpangoft2-1.0-0 \
        libharfbuzz0b \
        libharfbuzz-subset0 \
        libcairo2 \
        libgdk-pixbuf-2.0-0 \
        libffi8 \
        shared-mime-info \
        fonts-dejavu \
        fonts-liberation2 \
        fonts-noto-core \
        fonts-noto-color-emoji \
        chromium \
    && rm -rf /var/lib/apt/lists/*

COPY --from=tools /usr/local/bin/pandoc /usr/local/bin/typst /usr/local/bin/
COPY --from=mermaid /usr/local/bin/node /usr/local/bin/node
COPY --from=mermaid /opt/mermaid /opt/mermaid
RUN ln -s /opt/mermaid/node_modules/.bin/mmdc /usr/local/bin/mmdc && mmdc --version

# --- application -----------------------------------------------------------
WORKDIR /app

COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

COPY puppeteer-config.json ./
COPY themes ./themes
COPY app ./app

# Chromium and pandoc both want a writable HOME.
RUN useradd --create-home --uid 10001 appuser \
    && mkdir -p /tmp/cache \
    && chown -R appuser:appuser /app /tmp/cache
USER appuser

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=4).status == 200 else 1)"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
