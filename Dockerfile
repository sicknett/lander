# Lander: built with the Swift toolchain, run on a slim Ubuntu with only what the binary needs.

FROM swift:6.2-noble AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends libsqlite3-dev \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
# Dependencies first, so a code change does not fetch them again.
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources ./Sources
COPY Tests ./Tests
RUN swift build -c release --product lander --static-swift-stdlib \
 && cp "$(swift build -c release --show-bin-path)/lander" /usr/local/bin/lander \
 && strip /usr/local/bin/lander

FROM ubuntu:24.04
# libcurl is what Foundation's networking uses on Linux; sqlite3 holds Lander's data. setpriv
# (util-linux, in every Ubuntu image) lets the entrypoint drop from root to Lander's own user.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libcurl4 libsqlite3-0 tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --user-group --home-dir /data --shell /usr/sbin/nologin lander \
 && mkdir -p /data && chown lander:lander /data
COPY --from=build /usr/local/bin/lander /usr/local/bin/lander
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
# Starts as root only to give the data folder to Lander's user, then runs Lander as that user.
ENV LANDER_DATA=/data \
    LANDER_PORT=8096 \
    LANDER_HOST=0.0.0.0
EXPOSE 8096 7359/udp
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
