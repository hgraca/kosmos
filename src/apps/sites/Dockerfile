# One container: git to fetch each user's repository, node to build it, and the
# same process to serve the results.
FROM node:24-alpine
RUN apk add --no-cache git
WORKDIR /app
COPY server.js ./
COPY signup.js ./
ENV NODE_ENV=production
EXPOSE 8080
CMD ["node", "server.js"]
