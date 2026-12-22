FROM node:26

COPY . ./srv/www
WORKDIR /srv/www

ENV NODE_ENV=production

USER root

# Node 25 and later no longer bundle corepack: install it from npm first.
RUN npm install -g corepack@0.37.0 && corepack enable
RUN yarn install --immutable
RUN yarn build
