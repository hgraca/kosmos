# One image, five roles: git and node for the build, node alone to serve, to run
# the sync controller that starts builds, to sign a new person up, and to
# administer the object store on a member's behalf.
FROM node:24-alpine
RUN apk add --no-cache git
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY server.js backups.js session-guard.js signup.js social.js tester.js vouchers.js uuidv7.js compliance.js audit.js acceptance.js emails.js usage.js usage-collector.js feedback.js feedback-mail.js mail.js s3.js export.js import.js import-formats.js import-google.js import-microsoft.js import-convert.js import-imap.js import-nextcloud.js import-worker.js deletion.js builder.js sync.js sessions.js storage.js hosts.js ratelimit.js ./
COPY platform/src/legal ./legal/
ENV NODE_ENV=production
EXPOSE 8080
CMD ["node", "server.js"]
