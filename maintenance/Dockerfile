# Small nginx image that serves the static maintenance page.
# The ALB sends production traffic here while maintenance mode is on.
FROM public.ecr.aws/docker/library/nginx:1.28-alpine

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html

EXPOSE 80

HEALTHCHECK --interval=15s --timeout=5s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1/ || exit 1
