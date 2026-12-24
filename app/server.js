'use strict';

// Small Node.js website. No runtime dependencies, so the image builds fast.
const http = require('http');
const { createHandler } = require('./handler');
const { createCache } = require('./cache');

const PORT = Number(process.env.PORT || 3000);

// The cache connects in the background and reconnects by itself. The website
// works without it.
const cache = createCache();
cache.connect();

const server = http.createServer(createHandler({ cache }));

server.listen(PORT, '0.0.0.0', () => {
  console.log(`listening on ${PORT} as color=${process.env.COLOR || 'blue'} version=${process.env.IMAGE_TAG || 'dev'}`);
  if (cache.enabled) {
    console.log(`cache ${process.env.REDIS_TLS === 'true' ? 'tls' : 'tcp'}://${cache.host}:${cache.port}`);
  }
});

const shutdown = () => server.close(() => process.exit(0));
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
