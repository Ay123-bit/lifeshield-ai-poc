FROM node:22-alpine AS build
WORKDIR /app
COPY package*.json ./
RUN npm install
COPY index.html vite.config.js ./
COPY src ./src
RUN npm run build
FROM nginxinc/nginx-unprivileged:stable-alpine-slim
USER root
RUN apk add --no-cache ca-certificates
ENV NGINX_ENVSUBST_FILTER=API_UPSTREAM|API_SHARED_SECRET
COPY deploy/nginx.conf /etc/nginx/templates/default.conf.template
COPY --from=build /app/dist /usr/share/nginx/html
USER 101
EXPOSE 8080
