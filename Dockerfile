# syntax=docker/dockerfile:1.7
# GDXora — one image that runs anywhere (docker compose on a customer server, Cloud Run, any VM).
#   docker build -t gdxora .                           # the app (default target)
#   docker build -t gdxora-migrate --target migrate .  # the migration runner (psql + supabase/migrations)
# The frontend is built WITHOUT a Supabase URL/key: server/index.js injects them at run time
# (PUBLIC_SUPABASE_URL / PUBLIC_SUPABASE_ANON_KEY), so the same image serves every install.
# Behind a TLS-intercepting proxy, pass its CA for npm: --secret id=build_ca,src=/path/ca.pem
ARG NODE_IMAGE=node:22.24.0-alpine3.24
ARG PG_IMAGE=postgres:17.12-alpine3.24

# ── dependencies (install scripts off: the dev-only `supabase` CLI would download a binary) ──
FROM ${NODE_IMAGE} AS deps
WORKDIR /build
COPY package.json package-lock.json ./
RUN --mount=type=secret,id=build_ca,required=false \
    if [ -s /run/secrets/build_ca ]; then export NODE_EXTRA_CA_CERTS=/run/secrets/build_ca; fi; \
    npm ci --ignore-scripts --no-audit --no-fund

FROM ${NODE_IMAGE} AS prod-deps
WORKDIR /build
COPY package.json package-lock.json ./
RUN --mount=type=secret,id=build_ca,required=false \
    if [ -s /run/secrets/build_ca ]; then export NODE_EXTRA_CA_CERTS=/run/secrets/build_ca; fi; \
    npm ci --omit=dev --ignore-scripts --no-audit --no-fund && npm cache clean --force

# ── frontend build ───────────────────────────────────────────────────────────────────────────
FROM deps AS build
COPY index.html vite.config.js ./
COPY public ./public
COPY src ./src
RUN npm run build

# ── migration runner: psql + the SQL, nothing else ──────────────────────────────────────────
FROM ${PG_IMAGE} AS migrate
WORKDIR /gdxora
COPY scripts/migrate.sh ./scripts/migrate.sh
COPY supabase/selfhost ./supabase/selfhost
COPY supabase/migrations ./supabase/migrations
USER postgres
ENTRYPOINT ["/gdxora/scripts/migrate.sh"]
CMD ["up"]

# ── app (default target) ─────────────────────────────────────────────────────────────────────
FROM ${NODE_IMAGE} AS app
ENV NODE_ENV=production PORT=3000
WORKDIR /app
COPY --from=prod-deps /build/node_modules ./node_modules
COPY package.json vercel.json ./
COPY server ./server
COPY api ./api
COPY src/lib ./src/lib
COPY --from=build /build/dist ./dist
# files stay root-owned and read-only for the process; it runs as the unprivileged "node" user
USER node
EXPOSE 3000
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||3000)+'/healthz').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"
CMD ["node", "server/index.js"]
