//go:build openharmony_compat

package core

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestHarmonyDownloadMedia(t *testing.T) {
	root := t.TempDir()
	engine, err := newNativeEngine(root, filepath.Join(root, "cache"), filepath.Join(root, "downloads"))
	if err != nil {
		t.Fatal(err)
	}
	manager := engine.downloads
	var requests atomic.Int32
	var playlistRequests atomic.Int32
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/vod/index.m3u8":
			playlistRequests.Add(1)
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			io.WriteString(w, "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\na.ts\n#EXTINF:2,\nb.ts\n#EXT-X-ENDLIST\n")
		case "/vod/a.ts", "/vod/b.ts", "/vod/video.mp4":
			requests.Add(1)
			w.Header().Set("Content-Type", "application/octet-stream")
			io.WriteString(w, r.URL.Path)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(origin.Close)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for _, test := range []struct {
		name, request, entry string
		payloads             []string
	}{
		{"MP4", "video.mp4", "media.mp4", []string{"/vod/video.mp4"}},
		{"HLS", "index.m3u8", "index.m3u8", []string{"/vod/a.ts", "/vod/b.ts"}},
	} {
		t.Run(test.name, func(t *testing.T) {
			job := nativeDownloadJob{ID: test.name, Quality: 720}
			media := ProviderMedia{URL: origin.URL + "/vod/" + test.request, Quality: 720}
			directory := manager.jobDirectory(job)
			entry := filepath.Join(directory, test.entry)
			record := nativeDownloadRecord{nativeDownloadJob: job, File: test.entry}
			before := requests.Load()
			for attempt := range 3 {
				result, err := manager.transferMedia(ctx, job, media)
				if err != nil || result.file != test.entry || result.quality != 720 || !manager.rawFilesValid(record) {
					t.Fatalf("attempt %d: %+v, err=%v", attempt, result, err)
				}
				expected := int32(len(test.payloads))
				if attempt == 2 {
					expected++
				}
				if delta := requests.Load() - before; delta != expected {
					t.Fatalf("attempt %d downloaded %d assets, expected %d", attempt, delta, expected)
				}
				files := []string{test.entry}
				if test.entry == "index.m3u8" {
					playlist, err := os.ReadFile(entry)
					if err != nil {
						t.Fatal(err)
					}
					files = nil
					for _, line := range strings.Split(string(playlist), "\n") {
						if line != "" && !strings.HasPrefix(line, "#") {
							files = append(files, line)
						}
					}
				}
				if len(files) != len(test.payloads) {
					t.Fatalf("bad local playlist %q", files)
				}
				for i, file := range files {
					data, err := os.ReadFile(filepath.Join(directory, file))
					if err != nil || string(data) != test.payloads[i] {
						t.Fatalf("cached %s: %q %v", file, data, err)
					}
				}
				if attempt == 1 {
					if err := os.Remove(filepath.Join(directory, files[0])); err != nil {
						t.Fatal(err)
					}
					if manager.rawFilesValid(record) {
						t.Fatal("missing file accepted for conversion")
					}
				}
			}
		})
	}
	if playlistRequests.Load() != 3 {
		t.Fatalf("expected to refresh the playlist on each transfer, got %d requests", playlistRequests.Load())
	}
}
