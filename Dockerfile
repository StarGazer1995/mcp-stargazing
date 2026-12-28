FROM ghcr.io/astral-sh/uv:python3.13-bookworm-slim AS base

WORKDIR /app

# Install system dependencies required by rasterio (GDAL)
RUN apt-get update -qq && \
    apt-get install -y -qq --no-install-recommends libexpat1 git supervisor && \
    rm -rf /var/lib/apt/lists/*

# Set environment variables
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_NO_SYNC=1 \
    UV_HTTP_TIMEOUT=120 \
    PYTHONUNBUFFERED=1 \
    ASTROPY_IERS_AUTO_DOWNLOAD=0 \
    PATH="/app/.venv/bin:$PATH"

# Install system dependencies required by rasterio native extensions
RUN apt-get update && \
    apt-get install -y --no-install-recommends libgomp1 && \
    rm -rf /var/lib/apt/lists/*

# Copy dependency files
COPY pyproject.toml uv.lock ./

# Verify the same reviewed catalog for both image targets and PyPI.
# A nonempty mirror argument explicitly requests a fresh, fail-closed download.
FROM base AS data
COPY src/data/objects.json src/data/objects.sha256 ./src/data/
COPY scripts/download_data.py ./scripts/
ARG SIMBAD_SERVER=""
RUN sha256sum -c src/data/objects.sha256 && \
    if [ -n "$SIMBAD_SERVER" ]; then \
        uv sync --frozen --no-install-project --no-dev && \
        SIMBAD_SERVER="$SIMBAD_SERVER" uv run python scripts/download_data.py; \
    fi

# --- Test Stage ---
FROM base AS test

# Install dependencies including dev dependencies.
RUN python -m pip install --no-cache-dir setuptools wheel && \
    uv sync --frozen --no-install-project && \
    uv cache clean

# Copy application code
COPY . .
COPY --from=data /app/src/data/objects.json ./src/data/objects.json

# Install project including dev dependencies
RUN uv sync --frozen && \
    uv cache clean

# Run tests from the synced virtual environment.
ENTRYPOINT ["pytest"]
CMD ["-v"]

# --- Production Stage ---
FROM base AS production

# Install dependencies and clean cache to minimize image size
RUN python -m pip install --no-cache-dir setuptools wheel && \
    uv sync --frozen --no-install-project --no-dev --no-editable && \
    uv cache clean

# Copy application code
COPY . .
COPY --from=data /app/src/data/objects.json ./src/data/objects.json

# Install project (non-editable) and clean cache
RUN uv sync --frozen --no-dev --no-editable && \
    uv cache clean && \
    rm -f /app/.venv/.lock

# Copy supervisor configuration
COPY supervisord.conf /etc/supervisor/conf.d/supervisord.conf

# Expose ports (MCP + SPF web)
EXPOSE 3001 5001

# Run both services via supervisord
ENTRYPOINT ["supervisord"]
CMD ["-c", "/etc/supervisor/conf.d/supervisord.conf"]
