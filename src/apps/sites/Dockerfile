# One image, four roles: git and node for the build, node alone to serve, to run
# the sync controller that starts builds, and to sign a new person up.
FROM node:24-alpine
RUN apk add --no-cache git
WORKDIR /app
COPY server.js session-guard.js signup.js builder.js sync.js sessions.js hosts.js ratelimit.js ./
ENV NODE_ENV=production
EXPOSE 8080
CMD ["node", "server.js"]
