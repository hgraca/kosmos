# The member bucket S3 gateway: administration API and SigV4 data path in one
# Node process, with the seeder's administration CLI beside it.
FROM node:24-alpine
WORKDIR /app
COPY package.json gateway.js config.js store.js admin.js admin-cli.js s3proxy.js upstream.js sigv4.js ./
ENV NODE_ENV=production
EXPOSE 9000 9001
USER 1000:1000
CMD ["node", "gateway.js"]
