FROM node:22-bookworm

WORKDIR /app

COPY AUTZIPS/extracted/4gaBoards/4gaBoards/ /app/
COPY docker/4gaboards_source_coverage_register.js /app/coverage/4gaboards_source_coverage_register.js
COPY docker/4gaboards_db_init.js /app/coverage/agentoccam_db_init.js
COPY docker/4gaboards/start.sh /usr/local/bin/4gaboards-start.sh

RUN chmod +x /usr/local/bin/4gaboards-start.sh \
    && cd /app \
    && npm ci --ignore-scripts \
    && cd /app/client \
    && npm ci \
    && cd /app/server \
    && npm ci --omit=dev \
    && cd /app/client \
    && NODE_ENV=production BROWSER_COVERAGE=1 npm run build \
    && rm -rf /app/server/public/build \
    && rm -rf /app/server/public/static \
    && rm -f /app/server/public/asset-manifest.json \
        /app/server/public/coverage-browser-reporter.js \
        /app/server/public/favicon.ico \
        /app/server/public/index.html \
        /app/server/public/loading.css \
        /app/server/public/manifest.json \
        /app/server/public/robots.txt \
        /app/server/public/4gaboards192w.png \
        /app/server/public/4gaboards512w.png \
    && cp -a /app/client/build/. /app/server/public/ \
    && cp /app/client/build/index.html /app/server/views/index.ejs

WORKDIR /app/server

EXPOSE 1337 6969

CMD ["/usr/local/bin/4gaboards-start.sh"]
