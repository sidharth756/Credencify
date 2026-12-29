FROM maven:3.9-eclipse-temurin-17 AS build
WORKDIR /build

COPY services/eureka-server/pom.xml services/eureka-server/pom.xml
COPY services/eureka-server/src services/eureka-server/src
RUN mvn -f services/eureka-server/pom.xml -B clean package -DskipTests

COPY services/auth-service/pom.xml services/auth-service/pom.xml
COPY services/auth-service/src services/auth-service/src
RUN mvn -f services/auth-service/pom.xml -B clean package -DskipTests

COPY services/credential-service/pom.xml services/credential-service/pom.xml
COPY services/credential-service/src services/credential-service/src
RUN mvn -f services/credential-service/pom.xml -B clean package -DskipTests

COPY services/blockchain-service/pom.xml services/blockchain-service/pom.xml
COPY services/blockchain-service/src services/blockchain-service/src
RUN mvn -f services/blockchain-service/pom.xml -B clean package -DskipTests

COPY services/verification-service/pom.xml services/verification-service/pom.xml
COPY services/verification-service/src services/verification-service/src
RUN mvn -f services/verification-service/pom.xml -B clean package -DskipTests

COPY services/gateway_service/pom.xml services/gateway_service/pom.xml
COPY services/gateway_service/src services/gateway_service/src
RUN mvn -f services/gateway_service/pom.xml -B clean package -DskipTests

FROM eclipse-temurin:17-jre
WORKDIR /app

COPY --from=build /build/services/eureka-server/target/eureka-server-0.0.1-SNAPSHOT.jar /app/eureka-server.jar
COPY --from=build /build/services/auth-service/target/auth-service-0.0.1-SNAPSHOT.jar /app/auth-service.jar
COPY --from=build /build/services/credential-service/target/credential-service-0.0.1-SNAPSHOT.jar /app/credential-service.jar
COPY --from=build /build/services/blockchain-service/target/blockchain-service-0.0.1-SNAPSHOT.jar /app/blockchain-service.jar
COPY --from=build /build/services/verification-service/target/verification-service-0.0.1-SNAPSHOT.jar /app/verification-service.jar
COPY --from=build /build/services/gateway_service/target/gateway_service-0.0.1-SNAPSHOT.jar /app/gateway-service.jar

COPY start-backend.sh /app/start-backend.sh
RUN sed -i 's/\r$//' /app/start-backend.sh && chmod +x /app/start-backend.sh

EXPOSE 9000

CMD ["/bin/bash", "/app/start-backend.sh"]
