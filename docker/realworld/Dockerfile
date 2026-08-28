FROM node:22.20.0-bookworm

ENV CYPRESS_INSTALL_BINARY=0 \
    HUSKY=0

WORKDIR /usr/local/realworld

COPY AUTZIPS/extracted/realworld/cypress-realworld-app/package.json ./
COPY AUTZIPS/extracted/realworld/cypress-realworld-app/yarn.lock ./

RUN corepack enable \
    && yarn install --frozen-lockfile --ignore-scripts \
    && yarn patch-package

COPY AUTZIPS/extracted/realworld/cypress-realworld-app/ ./

EXPOSE 3203 3217
