FROM public.ecr.aws/docker/library/node:24-alpine

ENV NODE_ENV=production \
    PORT=3000

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# Certificates of all AWS regions, to verify the Aurora connection.
ADD --chmod=644 https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem ./rds-ca.pem

COPY server.js handler.js cache.js db.js error.html ./

# Run as the non-root user that ships with the Node image.
USER node

EXPOSE 3000

HEALTHCHECK --interval=15s --timeout=5s --start-period=15s --retries=3 \
  CMD wget -q -O - http://127.0.0.1:3000/health || exit 1

CMD ["node", "server.js"]
