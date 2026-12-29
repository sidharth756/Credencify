#!/usr/bin/env bash
set -euo pipefail

# Preserve Railway's public PORT for the API Gateway only;
# unset PORT so downstream services use their own fixed localhost ports.
GATEWAY_PORT="${PORT:-9000}"
unset PORT

JVM_OPTS="${SVC_JAVA_OPTS:--Xms64m -Xmx220m -XX:+UseSerialGC -XX:MaxMetaspaceSize=128m}"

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

wait_for_port() {
  local name="$1"
  local port="$2"
  local timeout="${3:-90}"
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
}

start_service() {
  local name="$1"
  shift
  echo "[credencify-backend] Starting ${name}..."
  java ${JVM_OPTS} "$@" > >(sed -u "s/^/[${name}] /") 2>&1 &
  PIDS+=($!)
}

# 1. Start Eureka Server first
start_service "eureka-server" -jar /app/eureka-server.jar --server.port=8761
wait_for_port "eureka-server" 8761 90

# 2. Start core microservices in parallel
start_service "auth-service" -jar /app/auth-service.jar \
  --server.port=8060 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/auth_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}"

start_service "credential-service" -jar /app/credential-service.jar \
  --server.port=8051 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/credential_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}"

start_service "blockchain-service" -jar /app/blockchain-service.jar \
  --server.port=8052

start_service "verification-service" -jar /app/verification-service.jar \
  --server.port=8053 \
  --spring.datasource.url="jdbc:mysql://${DB_HOST}:${DB_PORT}/verification_db?useSSL=false&allowPublicKeyRetrieval=true" \
  --spring.datasource.username="${DB_USER}" \
  --spring.datasource.password="${DB_PASS}"

# Give microservices a moment to bind ports & register with Eureka
wait_for_port "auth-service" 8060 90
wait_for_port "credential-service" 8051 90
wait_for_port "blockchain-service" 8052 90
wait_for_port "verification-service" 8053 90

# 3. Start API Gateway on Railway's public PORT
start_service "gateway-service" -jar /app/gateway-service.jar \
  --server.port="${GATEWAY_PORT}"

echo "[credencify-backend] All 6 services launched! Gateway listening on port ${GATEWAY_PORT}."

# Keep container running; exit cleanly if gateway or any JVM crashes unexpectedly
wait -n "${PIDS[@]}"
EXIT_CODE=$?
echo "[credencify-backend] A service exited with code ${EXIT_CODE}."
cleanup
exit "${EXIT_CODE}"
