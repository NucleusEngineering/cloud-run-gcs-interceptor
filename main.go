// Copyright 2024 Google LLC

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at

// 		https://www.apache.org/licenses/LICENSE-2.0

// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"cloud.google.com/go/storage"
	xdraw "golang.org/x/image/draw"
)

var (
	storageClient  *storage.Client
	originalBucket string
	cacheControl   string
	resizePattern  = regexp.MustCompile(`(?i)^(.+)_(\d+)x(\d+)\.(jpg|jpeg)$`)
)

func main() {
	// 1. Load configuration from environment variables
	originalBucket = os.Getenv("ORIGINAL_BUCKET")
	cacheControl = os.Getenv("CACHE_CONTROL")
	if cacheControl == "" {
		// Default to 1 year caching for CDN
		cacheControl = "public, max-age=31536000, must-revalidate"
	}

	if originalBucket == "" {
		log.Fatalf("Error: ORIGINAL_BUCKET environment variable must be set")
	}

	// 2. Initialize global Google Cloud Storage client for connection pooling/reuse
	ctx := context.Background()
	var err error
	storageClient, err = storage.NewClient(ctx)
	if err != nil {
		log.Fatalf("Failed to initialize Google Cloud Storage client: %v", err)
	}
	defer storageClient.Close()

	// 3. Define routes
	http.HandleFunc("/healthz", healthHandler)
	http.HandleFunc("/", imageHandler)

	// 4. Start HTTP Server
	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	log.Printf("Starting server on port %s...", port)
	log.Printf("Original Bucket: %s", originalBucket)
	log.Printf("Cache-Control Header: %s", cacheControl)

	if err := http.ListenAndServe(":"+port, nil); err != nil {
		log.Fatalf("Server failed to start: %v", err)
	}
}

// healthHandler is used for Cloud Run / Load Balancer health checks
func healthHandler(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusOK)
	w.Write([]byte("OK"))
}

// imageHandler handles the main interception logic
func imageHandler(w http.ResponseWriter, r *http.Request) {
	// Only allow GET/HEAD requests
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
		return
	}

	// Clean path to prevent path traversal
	path := filepath.Clean(r.URL.Path)
	if path == "/" || path == "." {
		http.Error(w, "Not Found", http.StatusNotFound)
		return
	}

	// Remove leading slash for GCS object key
	objectKey := strings.TrimPrefix(path, "/")

	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()

	// 1. Try to fetch from the Original Bucket
	origObj := storageClient.Bucket(originalBucket).Object(objectKey)
	origReader, err := origObj.NewReader(ctx)

	if err == nil {
		// Found! Stream it to the user.
		defer origReader.Close()
		log.Printf("GCS HIT for: %s", objectKey)
		serveObject(w, origReader, origReader.Attrs)
		return
	}

	if !errors.Is(err, storage.ErrObjectNotExist) {
		// An unexpected error occurred while reading from GCS
		log.Printf("Error reading Original Bucket for %s: %v", objectKey, err)
		http.Error(w, "Internal Server Error", http.StatusInternalServerError)
		return
	}

	// 2. GCS Miss! Check if this is a resizing request!
	baseKey, size, ext, ok := parseResizeRequest(objectKey)
	if !ok {
		// Not a valid resizing request, and not found.
		log.Printf("Not Found in Original: %s", objectKey)
		http.Error(w, "Image Not Found", http.StatusNotFound)
		return
	}

	// This is a resizing request! Let's find the original image.
	log.Printf("Resizing request detected for %s. Finding original...", objectKey)
	origResizeReader, _, err := getOriginalImageReader(ctx, baseKey, ext)
	if err != nil {
		if errors.Is(err, storage.ErrObjectNotExist) {
			log.Printf("Original image not found for resizing request: %s (tried base %s)", objectKey, baseKey)
			http.Error(w, "Original Image Not Found", http.StatusNotFound)
			return
		}
		log.Printf("Error looking up original image for %s: %v", objectKey, err)
		http.Error(w, "Internal Server Error", http.StatusInternalServerError)
		return
	}
	defer origResizeReader.Close()

	// Resize and encode the image
	resizedData, contentType, err := resizeAndEncode(origResizeReader, size, ext)
	if err != nil {
		log.Printf("Failed to resize image %s: %v", objectKey, err)
		http.Error(w, "Error resizing image", http.StatusInternalServerError)
		return
	}

	// Serve the resized image
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", cacheControl)
	w.Header().Set("Content-Length", fmt.Sprintf("%d", len(resizedData)))
	w.WriteHeader(http.StatusOK)
	if r.Method == http.MethodGet {
		w.Write(resizedData)
	}

	// Save to the Original Bucket in the background (so subsequent requests find it directly)
	go saveImageAsync(objectKey, resizedData, contentType)
}

// parseResizeRequest parses the object key and returns the base name, size, and extension if valid.
func parseResizeRequest(objectKey string) (baseKey string, size int, ext string, ok bool) {
	matches := resizePattern.FindStringSubmatch(objectKey)
	if len(matches) != 5 {
		return "", 0, "", false
	}

	baseKey = matches[1]
	widthStr := matches[2]
	heightStr := matches[3]
	ext = strings.ToLower(matches[4])

	if widthStr != heightStr {
		return "", 0, "", false
	}

	width, err := strconv.Atoi(widthStr)
	if err != nil {
		return "", 0, "", false
	}

	// Check if size is supported
	switch width {
	case 64, 128, 256, 512:
		// Supported
	default:
		return "", 0, "", false
	}

	return baseKey, width, ext, true
}

// getOriginalImageReader searches for the original image in the original bucket trying different extensions.
func getOriginalImageReader(ctx context.Context, baseKey, ext string) (io.ReadCloser, string, error) {
	// Try the requested extension first
	extensions := []string{"." + ext}
	// Add other extensions to try
	for _, e := range []string{".jpg", ".jpeg"} {
		if e != "."+ext {
			extensions = append(extensions, e)
		}
	}

	for _, e := range extensions {
		origKey := baseKey + e
		origObj := storageClient.Bucket(originalBucket).Object(origKey)
		reader, err := origObj.NewReader(ctx)
		if err == nil {
			log.Printf("Found original image: %s", origKey)
			return reader, origKey, nil
		}
		if !errors.Is(err, storage.ErrObjectNotExist) {
			return nil, "", err
		}
	}

	return nil, "", storage.ErrObjectNotExist
}

// resizeAndEncode decodes the image, resizes it to a square of the given size, and encodes it to the target extension.
func resizeAndEncode(origReader io.Reader, size int, targetExt string) ([]byte, string, error) {
	img, _, err := image.Decode(origReader)
	if err != nil {
		return nil, "", fmt.Errorf("failed to decode image: %w", err)
	}

	rect := image.Rect(0, 0, size, size)
	dst := image.NewRGBA(rect)

	// Use BiLinear scaling from x/image/draw
	xdraw.BiLinear.Scale(dst, rect, img, img.Bounds(), xdraw.Over, nil)

	var buf bytes.Buffer
	var contentType string
	switch targetExt {
	case "jpg", "jpeg":
		contentType = "image/jpeg"
		err = jpeg.Encode(&buf, dst, nil)
	default:
		return nil, "", fmt.Errorf("unsupported output format: %s", targetExt)
	}

	if err != nil {
		return nil, "", fmt.Errorf("failed to encode image: %w", err)
	}

	return buf.Bytes(), contentType, nil
}

// saveImageAsync writes the image content to the original bucket asynchronously.
func saveImageAsync(key string, content []byte, contentType string) {
	bgCtx, bgCancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer bgCancel()

	writer := storageClient.Bucket(originalBucket).Object(key).NewWriter(bgCtx)
	writer.ContentType = contentType
	writer.CacheControl = cacheControl

	if _, err := writer.Write(content); err != nil {
		log.Printf("Background write failed for %s: %v", key, err)
		return
	}

	if err := writer.Close(); err != nil {
		log.Printf("Failed to close background writer for %s: %v", key, err)
		return
	}

	log.Printf("Successfully saved %s in GCS Original Bucket", key)
}

// serveObject streams the GCS object attributes and data to the HTTP response
func serveObject(w http.ResponseWriter, reader io.Reader, attrs storage.ReaderObjectAttrs) {
	w.Header().Set("Content-Type", attrs.ContentType)
	w.Header().Set("Cache-Control", cacheControl)
	w.Header().Set("Content-Length", fmt.Sprintf("%d", attrs.Size))
	w.WriteHeader(http.StatusOK)

	// Stream the data
	if _, err := io.Copy(w, reader); err != nil {
		log.Printf("Error streaming response: %v", err)
	}
}
