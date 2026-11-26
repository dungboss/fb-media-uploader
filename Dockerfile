# One image, two commands: compose.yaml runs it as `web` (next start) and as
# `worker` (tsx workers/media-upload-worker.ts). Not Next's `standalone`
# output: the worker imports lib/* straight from source via tsx, so the image
# must carry the source tree and runtime node_modules anyway.

FROM node:22-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
# No secrets needed at build time: every env var is read at request time.
RUN npm run build \
  && npm prune --omit=dev \
  && npm cache clean --force

FROM node:22-alpine AS runtime
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000
COPY --from=build --chown=node:node /app ./
# Local-folder uploads are staged in /app/.data by `web` and read by `worker`
# (lib/media-upload/local-upload-store.ts). Created here, owned by `node`, so
# the named volume mounted over it inherits writable ownership.
RUN mkdir -p /app/.data/local-uploads && chown -R node:node /app/.data
USER node
EXPOSE 3000
CMD ["node_modules/.bin/next", "start", "-H", "0.0.0.0"]
