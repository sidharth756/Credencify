#!/usr/bin/env bash
set -euo pipefail

# Preserve Railway's public PORT for the API Gateway only;
# unset PORT so downstream services use their own fixed localhost ports.
GATEWAY_PORT="${PORT:-9000}"
unset PORT

# Low-memory JVM flags tuned for running all 6 Spring Boot services inside one container
JVM_OPTS="${SVC_JAVA_OPTS:--Xms32m -Xmx140m -XX:+UseSerialGC -XX:TieredStopAtLevel=1 -XX:ReservedCodeCacheSize=32m -Xss256k -XX:MinHeapFreeRatio=10 -XX:MaxHeapFreeRatio=20 -XX:MaxMetaspaceSize=144m -Djava.security.egd=file:/dev/./urandom}"

# Compact Spring Boot runtime settings (smaller pools & threads)
COMMON_ARGS=(
  --spring.jpa.show-sql=false
  --spring.jpa.open-in-view=false
  --spring.datasource.hikari.maximum-pool-size=3
  --spring.datasource.hikari.minimum-idle=1
  --server.tomcat.threads.max=10
  --server.tomcat.threads.min-spare=2
)

# Shared MySQL connection details (private Railway networking by default)
DB_HOST="${MYSQL_HOST:-${MYSQLHOST:-mysql.railway.internal}}"
DB_PORT="${MYSQL_PORT:-${MYSQLPORT:-3306}}"
DB_USER="${MYSQL_USER:-${MYSQLUSER:-${SPRING_DATASOURCE_USERNAME:-root}}}"
DB_PASS="${MYSQL_PASSWORD:-${MYSQLPASSWORD:-${SPRING_DATASOURCE_PASSWORD:-}}}"

# All 6 Spring Boot services run together in this container, so they communicate on localhost
export EUREKA_CLIENT_SERVICEURL_DEFAULTZONE="http://localhost:8761/eureka/"
export EUREKA_INSTANCE_PREFER_IP_ADDRESS="true"
export EUREKA_INSTANCE_HOSTNAME="localhost"

export HEALTH_URL_EUREKA="http://localhost:8761/actuator/health"
export HEALTH_URL_AUTH="http://localhost:8060/api/v1.0/actuator/health"
export HEALTH_URL_CREDENTIAL="http://localhost:8051/actuator/health"
export HEALTH_URL_VERIFICATION="http://localhost:8053/actuator/health"
export HEALTH_URL_BLOCKCHAIN="http://localhost:8052/actuator/health"
export HEALTH_URL_GATEWAY="http://localhost:${GATEWAY_PORT}/actuator/health"

# Graceful shutdown of all child JVMs on SIGTERM/SIGINT
PIDS=()
cleanup() {
  echo "[credencify-backend] Shutting down services..."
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
    echo "[credencify-backend] MEM after ${label}: ${used_mb}MB / ${max_mb}"
  fi
}

wait_for_port() {
  local name="$1"
  local port="$2"
  local timeout="${3:-120}"
  local elapsed=0
  echo "[credencify-backend] Waiting for ${name} on port ${port}..."
  while ! (echo >/dev/tcp/127.0.0.1/"${port}") >/dev/null 2>&1; do
    sleep 1
    elapsed=$((elapsed + 1))
    if [ "$elapsed" -ge "$timeout" ]; then
      echo "[credencify-backend] WARNING: ${name} did not open port ${port} within ${timeout}s; continuing..."
      return 0
    fi
  done
  echo "[credencify-backend] ${name} is listening on port ${port} (${elapsed}s)."
  log_mem "$name"
}

start_service() {
  local name="$1"
  shift
  echo "[credencify-backend] Starting ${name}..."
  java ${JVM_OPTS} "$@" > >(sed -u "s/^/[${name}] /") 2>&1 &
  PIDS+=($!)
}

log_mem "boot"

# Start sequentially to eliminate simultaneous startup CPU/RAM spikes
start_service "eureka-server" -jar /app/eureka-server.jar \
  --server.port=8761 \
  --server.tomcat.threads.max=8 \
  --server.tomcat.threads.min-spare=1
wait_for_port "eureka-server" 8761 120

start_service "auth-service" -jar /app/auth-service.jar \
  --server.port=8060 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/auth_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}" \
  "${COMMON_ARGS[@]}"
wait_for_port "auth-service" 8060 120

start_service "credential-service" -jar /app/credential-service.jar \
  --server.port=8051 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/credential_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}" \
  "${COMMON_ARGS[@]}"
wait_for_port "credential-service" 8051 120

start_service "blockchain-service" -jar /app/blockchain-service.jar \
  --server.port=8052 \
  --server.tomcat.threads.max=8 \
  --server.tomcat.threads.min-spare=1
wait_for_port "blockchain-service" 8052 120

start_service "verification-service" -jar /app/verification-service.jar \
  --server.port=8053 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/verification_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}" \
  "${COMMON_ARGS[@]}"
wait_for_port "verification-service" 8053 120

start_service "gateway-service" -jar /app/gateway-service.jar \
  --server.port="${GATEWAY_PORT}"
wait_for_port "gateway-service" "${GATEWAY_PORT}" 120

echo "[credencify-backend] All 6 services launched! Gateway listening on port ${GATEWAY_PORT}."

# Keep container running; exit cleanly if any JVM crashes unexpectedly
wait -n "${PIDS[@]}"
EXIT_CODE=$?
echo "[credencify-backend] A service exited with code ${EXIT_CODE}."
cleanup
exit "${EXIT_CODE}"
