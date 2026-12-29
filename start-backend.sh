#!/usr/bin/env bash
set -euo pipefail

ROLE="${ROLE:-all}"
CORE_HOST="${CORE_HOST:-credencify-core.railway.internal}"
APPS_HOST="${APPS_HOST:-credencify-apps.railway.internal}"

# Preserve Railway's public PORT for the API Gateway only;
# unset PORT so downstream services use their own fixed ports.
GATEWAY_PORT="${PORT:-9000}"
unset PORT

# Compact JVM flags tuned for Railway's 953MB container limit
JVM_OPTS_LIGHT="${SVC_JAVA_OPTS_LIGHT:--Xms32m -Xmx128m -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -XX:ReservedCodeCacheSize=32m -Xss256k -XX:MinHeapFreeRatio=10 -XX:MaxHeapFreeRatio=20 -XX:MaxMetaspaceSize=128m -Djava.security.egd=file:/dev/./urandom}"
JVM_OPTS_DB="${SVC_JAVA_OPTS_DB:--Xms32m -Xmx160m -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -XX:ReservedCodeCacheSize=32m -Xss256k -XX:MinHeapFreeRatio=10 -XX:MaxHeapFreeRatio=20 -XX:MaxMetaspaceSize=144m -Djava.security.egd=file:/dev/./urandom}"

COMMON_DB_ARGS=(
  --spring.jpa.show-sql=false
  --spring.jpa.open-in-view=false
  --spring.datasource.hikari.maximum-pool-size=3
  --spring.datasource.hikari.minimum-idle=1
  --server.tomcat.threads.max=10
  --server.tomcat.threads.min-spare=2
)

# Shared MySQL connection details (private Railway networking)
DB_HOST="${MYSQL_HOST:-${MYSQLHOST:-mysql.railway.internal}}"
DB_PORT="${MYSQL_PORT:-${MYSQLPORT:-3306}}"
DB_USER="${MYSQL_USER:-${MYSQLUSER:-${SPRING_DATASOURCE_USERNAME:-root}}}"
DB_PASS="${MYSQL_PASSWORD:-${MYSQLPASSWORD:-${SPRING_DATASOURCE_PASSWORD:-}}}"

# Graceful shutdown of all child JVMs on SIGTERM/SIGINT
PIDS=()
cleanup() {
  echo "[credencify:${ROLE}] Shutting down services..."
  for pid in "${PIDS[@]:-}"; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  wait || true
}
trap cleanup SIGTERM SIGINT

log_mem() {
  local label="$1"
  if [ -r /sys/fs/cgroup/memory.current ]; then
    local used_mb
    used_mb=$(( $(cat /sys/fs/cgroup/memory.current) / 1048576 ))
    local max_raw
    max_raw="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo unknown)"
    local max_mb="$max_raw"
    if [[ "$max_raw" =~ ^[0-9]+$ ]]; then
      max_mb="$(( max_raw / 1048576 ))MB"
    fi
    echo "[credencify:${ROLE}] MEM after ${label}: ${used_mb}MB / ${max_mb}"
  fi
}

wait_for_port() {
  local name="$1"
  local port="$2"
  local timeout="${3:-120}"
  local elapsed=0
  echo "[credencify:${ROLE}] Waiting for ${name} on port ${port}..."
  while ! (echo >/dev/tcp/127.0.0.1/"${port}") >/dev/null 2>&1; do
    sleep 1
    elapsed=$((elapsed + 1))
    if [ "$elapsed" -ge "$timeout" ]; then
      echo "[credencify:${ROLE}] WARNING: ${name} did not open port ${port} within ${timeout}s; continuing..."
      return 0
    fi
  done
  echo "[credencify:${ROLE}] ${name} is listening on port ${port} (${elapsed}s)."
  log_mem "$name"
}

start_service() {
  local name="$1"
  local opts="$2"
  shift 2
  echo "[credencify:${ROLE}] Starting ${name}..."
  java ${opts} "$@" > >(sed -u "s/^/[${name}] /") 2>&1 &
  PIDS+=($!)
}

start_core() {
  export EUREKA_CLIENT_SERVICEURL_DEFAULTZONE="http://localhost:8761/eureka/"
  export EUREKA_INSTANCE_PREFER_IP_ADDRESS="false"
  export EUREKA_INSTANCE_HOSTNAME="${CORE_HOST}"

  # 1. Eureka Server (8761)
  start_service "eureka-server" "${JVM_OPTS_LIGHT}" -jar /app/eureka-server.jar \
    --server.port=8761 \
    --server.tomcat.threads.max=8 \
    --server.tomcat.threads.min-spare=1
  wait_for_port "eureka-server" 8761 120

  # 2. Auth Service (8060)
  start_service "auth-service" "${JVM_OPTS_DB}" -jar /app/auth-service.jar \
    --server.port=8060 \
    --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/auth_db?useSSL=false&allowPublicKeyRetrieval=true" \
    --spring.datasource.username="${DB_USER}" \
    --spring.datasource.password="${DB_PASS}" \
    "${COMMON_DB_ARGS[@]}"
  wait_for_port "auth-service" 8060 120

  # 3. API Gateway (public PORT) — pass full route definitions so CLI override never empties predicates
  start_service "gateway-service" "${JVM_OPTS_LIGHT}" -jar /app/gateway-service.jar \
    --server.port="${GATEWAY_PORT}" \
    --spring.cloud.gateway.routes[0].id=verification-service \
    --spring.cloud.gateway.routes[0].uri="http://${APPS_HOST}:8053" \
    --spring.cloud.gateway.routes[0].predicates[0]=Path=/api/v1.0/verify/** \
    --spring.cloud.gateway.routes[1].id=auth-service \
    --spring.cloud.gateway.routes[1].uri="http://localhost:8060" \
    --spring.cloud.gateway.routes[1].predicates[0]=Path=/api/v1.0/** \
    --spring.cloud.gateway.routes[2].id=credential-service \
    --spring.cloud.gateway.routes[2].uri="http://${APPS_HOST}:8051" \
    --spring.cloud.gateway.routes[2].predicates[0]=Path=/api/certificates/**
  wait_for_port "gateway-service" "${GATEWAY_PORT}" 120

  echo "[credencify:core] Core services launched! Gateway listening on port ${GATEWAY_PORT}."
}

start_apps() {
  export EUREKA_CLIENT_SERVICEURL_DEFAULTZONE="http://${CORE_HOST}:8761/eureka/"
  export EUREKA_INSTANCE_PREFER_IP_ADDRESS="false"
  export EUREKA_INSTANCE_HOSTNAME="${APPS_HOST}"

  export HEALTH_URL_EUREKA="http://${CORE_HOST}:8761/actuator/health"
  export HEALTH_URL_AUTH="http://${CORE_HOST}:8060/api/v1.0/actuator/health"
  export HEALTH_URL_GATEWAY="http://${CORE_HOST}:${CORE_GATEWAY_PORT:-8080}/actuator/health"
  export HEALTH_URL_CREDENTIAL="http://localhost:8051/actuator/health"
  export HEALTH_URL_BLOCKCHAIN="http://localhost:8052/actuator/health"
  export HEALTH_URL_VERIFICATION="http://localhost:8053/actuator/health"

  # 1. Credential Service (8051)
  start_service "credential-service" "${JVM_OPTS_DB}" -jar /app/credential-service.jar \
    --server.port=8051 \
    --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/credential_db?useSSL=false&allowPublicKeyRetrieval=true" \
    --spring.datasource.username="${DB_USER}" \
    --spring.datasource.password="${DB_PASS}" \
    --spring.cloud.openfeign.client.config.blockchain-service.url="http://localhost:8052" \
    "${COMMON_DB_ARGS[@]}"
  wait_for_port "credential-service" 8051 120

  # 2. Blockchain Service (8052)
  start_service "blockchain-service" "${JVM_OPTS_LIGHT}" -jar /app/blockchain-service.jar \
    --server.port=8052 \
    --server.tomcat.threads.max=8 \
    --server.tomcat.threads.min-spare=1
  wait_for_port "blockchain-service" 8052 120

  # 3. Verification Service (8053)
  start_service "verification-service" "${JVM_OPTS_DB}" -jar /app/verification-service.jar \
    --server.port=8053 \
    --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/verification_db?useSSL=false&allowPublicKeyRetrieval=true" \
    --spring.datasource.username="${DB_USER}" \
    --spring.datasource.password="${DB_PASS}" \
    --spring.cloud.openfeign.client.config.blockchain-service.url="http://localhost:8052" \
    --spring.cloud.openfeign.client.config.credential-service.url="http://localhost:8051" \
    "${COMMON_DB_ARGS[@]}"
  wait_for_port "verification-service" 8053 120

  echo "[credencify:apps] App services launched! (credential:8051, blockchain:8052, verification:8053)"
}

log_mem "boot"

case "${ROLE}" in
  core)
    start_core
    ;;
  apps)
    start_apps
    ;;
  all)
    CORE_HOST="localhost"
    APPS_HOST="localhost"
    start_core
    start_apps
    ;;
  *)
    echo "[credencify] ERROR: Unknown ROLE='${ROLE}'. Use 'core', 'apps', or 'all'."
    exit 1
    ;;
esac

# Keep container running; exit cleanly if any JVM crashes unexpectedly
wait -n "${PIDS[@]}"
EXIT_CODE=$?
echo "[credencify:${ROLE}] A service exited with code ${EXIT_CODE}."
cleanup
exit "${EXIT_CODE}"
