FROM dart:stable AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    cmake \
    git \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY . .

RUN dart pub get
RUN dart build cli --target bin/server.dart -o build-server \
    && dart build cli --target bin/worker.dart -o build-worker

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/build-server/bundle/ /app/server/
COPY --from=build /app/build-worker/bundle/ /app/worker/
CMD ["/app/server/bin/server"]
