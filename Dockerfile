# Copyright 2024 Google LLC

# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at

# 	https://www.apache.org/licenses/LICENSE-2.0

# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# ==========================================
# 1. Build Stage
# ==========================================
FROM golang:1.25-alpine AS builder

# Install build dependencies
RUN apk add --no-cache git

# Set working directory
WORKDIR /app

# Copy go.mod and go.sum first for dependency caching
COPY go.mod go.sum ./

# Download dependencies
RUN go mod download

# Copy the rest of the source code
COPY . .

# Build the binary statically
# CGO_ENABLED=0 disables C dependencies, making the binary completely self-contained
# GOOS=linux targets Linux OS
# -ldflags="-s -w" strips debugging symbols to reduce binary size by ~30%
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o cloud-intercept-proxy .

# ==========================================
# 2. Production Stage
# ==========================================
FROM gcr.io/distroless/static-debian12

# Copy the compiled binary from the builder stage
COPY --from=builder /app/cloud-intercept-proxy /cloud-intercept-proxy

# Use the pre-configured non-root user (UID 65532)
USER 65532:65532

# Expose the default port
EXPOSE 8080

# Run the binary directly
ENTRYPOINT ["/cloud-intercept-proxy"]
