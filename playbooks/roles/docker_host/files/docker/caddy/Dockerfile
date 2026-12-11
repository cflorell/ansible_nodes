FROM public.ecr.aws/docker/library/caddy:2.11.9-builder AS builder
# porkbun:     DNS-01 solver for the *.<domain> wildcard certificate.
# ratelimit:   throttles the login endpoints of the services
# crowdsec:    bouncer that blocks request from IPs with a CrowdSec ban
#              decision against them (LAPI on the crowdsec container)

RUN xcaddy build \
    --with github.com/caddy-dns/porkbun \
    --with github.com/mholt/caddy-ratelimit \
    --with github.com/hslatman/caddy-crowdsec-bouncer/http@v0.15.1

FROM public.ecr.aws/docker/library/caddy:2.11.9-alpine
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
