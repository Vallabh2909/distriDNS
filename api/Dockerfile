# ---- Build Stage ----
FROM golang:1.25.5-alpine AS builder

WORKDIR /src

COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -ldflags="-s -w" -o api-server .

# ---- Final Stage ----
FROM scratch

WORKDIR /app

# Copy static binary
COPY --from=builder /src/api-server .

EXPOSE 8000
ENTRYPOINT ["/app/api-server"]
