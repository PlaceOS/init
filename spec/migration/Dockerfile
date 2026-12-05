FROM placeos/crystal:latest

WORKDIR /app

COPY . /app

# Use the same Models release as shard.lock.
RUN git clone --branch v9.126.0 --depth 1 https://github.com/PlaceOS/models
RUN mv ./models/migration/db ./db

ENV PATH /app/bin:$PATH

RUN shards build

ENTRYPOINT [ "/app/run.sh" ]
