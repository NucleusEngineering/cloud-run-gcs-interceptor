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
	"image"
	"image/color"
	"image/png"
	"testing"
)

func TestParseResizeRequest(t *testing.T) {
	tests := []struct {
		name        string
		objectKey   string
		wantBaseKey string
		wantSize    int
		wantExt     string
		wantOk      bool
	}{
		{
			name:        "Valid PNG 64x64",
			objectKey:   "images/profile_64x64.png",
			wantBaseKey: "images/profile",
			wantSize:    64,
			wantExt:     "png",
			wantOk:      true,
		},
		{
			name:        "Valid JPG 128x128",
			objectKey:   "avatar_128x128.jpg",
			wantBaseKey: "avatar",
			wantSize:    128,
			wantExt:     "jpg",
			wantOk:      true,
		},
		{
			name:        "Valid JPEG 512x512",
			objectKey:   "nested/dir/pic_512x512.jpeg",
			wantBaseKey: "nested/dir/pic",
			wantSize:    512,
			wantExt:     "jpeg",
			wantOk:      true,
		},
		{
			name:      "Invalid Size 100x100",
			objectKey: "pic_100x100.png",
			wantOk:    false,
		},
		{
			name:      "Non-square size 64x128",
			objectKey: "pic_64x128.png",
			wantOk:    false,
		},
		{
			name:      "Unsupported Format gif",
			objectKey: "pic_64x64.gif",
			wantOk:    false,
		},
		{
			name:      "No pattern",
			objectKey: "pic.png",
			wantOk:    false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			baseKey, size, ext, ok := parseResizeRequest(tt.objectKey)
			if ok != tt.wantOk {
				t.Errorf("parseResizeRequest() ok = %v, want %v", ok, tt.wantOk)
				return
			}
			if ok {
				if baseKey != tt.wantBaseKey {
					t.Errorf("parseResizeRequest() baseKey = %v, want %v", baseKey, tt.wantBaseKey)
				}
				if size != tt.wantSize {
					t.Errorf("parseResizeRequest() size = %v, want %v", size, tt.wantSize)
				}
				if ext != tt.wantExt {
					t.Errorf("parseResizeRequest() ext = %v, want %v", ext, tt.wantExt)
				}
			}
		})
	}
}

func TestResizeAndEncode(t *testing.T) {
	// 1. Create a 100x100 source image (red square)
	srcImg := image.NewRGBA(image.Rect(0, 0, 100, 100))
	for y := 0; y < 100; y++ {
		for x := 0; x < 100; x++ {
			srcImg.Set(x, y, color.RGBA{255, 0, 0, 255})
		}
	}

	// Encode to PNG
	var srcBuf bytes.Buffer
	if err := png.Encode(&srcBuf, srcImg); err != nil {
		t.Fatalf("failed to encode source image: %v", err)
	}

	// 2. Resize to 64x64 PNG
	resizedBytes, contentType, err := resizeAndEncode(&srcBuf, 64, "png")
	if err != nil {
		t.Fatalf("resizeAndEncode failed: %v", err)
	}

	if contentType != "image/png" {
		t.Errorf("expected contentType image/png, got %s", contentType)
	}

	// 3. Decode and verify bounds
	decodedImg, err := png.Decode(bytes.NewReader(resizedBytes))
	if err != nil {
		t.Fatalf("failed to decode resized image: %v", err)
	}

	bounds := decodedImg.Bounds()
	if bounds.Dx() != 64 || bounds.Dy() != 64 {
		t.Errorf("expected bounds 64x64, got %dx%d", bounds.Dx(), bounds.Dy())
	}
}
