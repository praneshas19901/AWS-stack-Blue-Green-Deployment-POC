# Small nginx image that serves the static maintenance page.
# The ALB sends production traffic here while maintenance mode is on.
FROM nginx:1.27-alpine

COPY index.html /usr/share/nginx/html/index.html

EXPOSE 80
