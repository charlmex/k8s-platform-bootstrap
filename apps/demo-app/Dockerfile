# Static binary on distroless: no shell, no package manager, runs as non-root
# (UID 65532), works with a read-only root filesystem.
FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY *.go ./
ARG VERSION=dev
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" -o /demo-app .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /demo-app /demo-app
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/demo-app"]
