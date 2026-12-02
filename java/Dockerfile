FROM eclipse-temurin:21-jdk-jammy

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=America/Sao_Paulo

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        maven \
        git \
        cron \
        tzdata \
        util-linux \
        ca-certificates \
        curl \
        fontconfig \
        fonts-dejavu-core \
    && ln -snf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime \
    && echo "America/Sao_Paulo" > /etc/timezone \
    && fc-cache -f \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/trackcommerce-log

COPY entrypoint.sh /usr/local/bin/java-entrypoint.sh
COPY run-alertas.sh /usr/local/bin/run-alertas.sh
COPY run-relatorio.sh /usr/local/bin/run-relatorio.sh
COPY crontab /etc/cron.d/trackcommerce-cron

RUN chmod +x /usr/local/bin/java-entrypoint.sh /usr/local/bin/run-alertas.sh /usr/local/bin/run-relatorio.sh \
    && chmod 0644 /etc/cron.d/trackcommerce-cron \
    && ln -sf /opt/java/openjdk/bin/java /usr/local/bin/java \
    && mkdir -p /var/log/trackcommerce

ENTRYPOINT ["/usr/local/bin/java-entrypoint.sh"]
