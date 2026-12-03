FROM python:3.12-slim

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=America/Sao_Paulo \
    PYTHONUNBUFFERED=1

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        git \
        cron \
        tzdata \
        util-linux \
        ca-certificates \
    && ln -snf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime \
    && echo "America/Sao_Paulo" > /etc/timezone \
    && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir boto3 mysql-connector-python python-dotenv

WORKDIR /opt/trackcommerce-captura

COPY entrypoint.sh /usr/local/bin/pricing-entrypoint.sh
COPY run-pricing.sh /usr/local/bin/run-pricing.sh
COPY crontab /etc/cron.d/trackcommerce-pricing-cron

RUN chmod +x /usr/local/bin/pricing-entrypoint.sh /usr/local/bin/run-pricing.sh \
    && chmod 0644 /etc/cron.d/trackcommerce-pricing-cron \
    && mkdir -p /var/log/trackcommerce

ENTRYPOINT ["/usr/local/bin/pricing-entrypoint.sh"]
