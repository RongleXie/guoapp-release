package core

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestModuleRepositoryCanonicalURLs(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "test", "fixtures", "module_repository_urls.json"))
	if err != nil {
		t.Fatal(err)
	}
	var cases [][2]string
	if err := json.Unmarshal(raw, &cases); err != nil {
		t.Fatal(err)
	}
	for _, item := range cases {
		actual, err := normalizeModuleIndexURL(item[0])
		if err != nil || actual != item[1] {
			t.Errorf("normalize %q = %q, %v, want %q", item[0], actual, err, item[1])
		}
	}
}

func TestModuleOriginInstallRestartSwitchFailureAndLocalImport(t *testing.T) {
	manifest, err := os.ReadFile(filepath.Join("..", "module_example", "jsexample", moduleManifest))
	if err != nil {
		t.Fatal(err)
	}
	code, err := os.ReadFile(filepath.Join("..", "module_example", "jsexample", moduleEntry))
	if err != nil {
		t.Fatal(err)
	}
	manifest = []byte(strings.ReplaceAll(string(manifest), "jsexample", "origin-example"))
	files := map[string][]byte{moduleManifest: manifest, moduleEntry: code}
	hashes := map[string]string{moduleManifest: moduleDigest(manifest), moduleEntry: moduleDigest(code)}
	index, _ := json.Marshal(map[string]any{"modules": []moduleIndexEntry{{ID: "origin-example", Name: "Origin example", Version: "1.0.0", API: 1, Repo: "owner/example", Tag: "v1", SHA256: hashes}}})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "index.json") {
			_, _ = w.Write(index)
			return
		}
		if raw := files[filepath.Base(r.URL.Path)]; raw != nil {
			_, _ = w.Write(raw)
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()
	oldPatterns := moduleFileAddresses
	moduleFileAddresses = []string{server.URL + "/files/%s/%s/%s"}
	defer func() { moduleFileAddresses = oldPatterns }()
	engine := &nativeEngine{downloader: &Downloader{cfg: Config{dataDir: t.TempDir()}, client: server.Client()}, cacheDirectory: t.TempDir()}
	defer engine.uninstallModule("origin-example")
	ctx := context.Background()
	a, b := server.URL+"/a/index.json", server.URL+"/b/index.json"
	first, err := engine.prepareModule(ctx, "", a, "origin-example", false)
	if err != nil || first.IndexURL != a {
		t.Fatalf("prepare origin: %+v %v", first, err)
	}
	if _, err := engine.installModule(first.Token); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(engine.downloader.moduleRoot(), first.ID)
	if got := readModuleOrigin(directory).IndexURL; got != a {
		t.Fatalf("stored origin %q", got)
	}
	restarted := &nativeEngine{downloader: engine.downloader, cacheDirectory: engine.cacheDirectory}
	modules, err := restarted.modules()
	if err != nil || len(modules) != 1 || modules[0].IndexURL != a {
		t.Fatalf("restart modules %+v %v", modules, err)
	}
	stale, err := engine.prepareModule(ctx, "", a, first.ID, false)
	if err != nil {
		t.Fatal(err)
	}
	next, err := engine.prepareModule(ctx, "", b, first.ID, false)
	if err != nil || next.PreviousIndexURL != a || next.IndexURL != b {
		t.Fatalf("switch preview %+v %v", next, err)
	}
	if _, err := engine.installModule(next.Token); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.installModule(stale.Token); err == nil {
		t.Fatal("late old-repository preview replaced current install")
	}
	if readModuleOrigin(directory).IndexURL != b {
		t.Fatal("stale install changed origin")
	}
	files[moduleEntry] = []byte("invalid hash")
	if _, err := engine.prepareModule(ctx, "", a, first.ID, false); err == nil {
		t.Fatal("tampered package accepted")
	}
	if readModuleOrigin(directory).IndexURL != b {
		t.Fatal("failed download changed origin")
	}
	claimed, _ := json.Marshal(moduleOrigin{IndexURL: a, Manifest: moduleDigest(manifest), Code: moduleDigest(code)})
	local := testModulePackage(t, "", map[string]string{moduleManifest: string(manifest), moduleEntry: string(code), moduleOriginFile: string(claimed)})
	preview, err := engine.prepareModule(ctx, local, "", "", false)
	if err != nil || preview.IndexURL != "" || preview.PreviousIndexURL != b {
		t.Fatalf("local preview %+v %v", preview, err)
	}
	if _, err := engine.installModule(preview.Token); err != nil {
		t.Fatal(err)
	}
	if readModuleOrigin(directory).IndexURL != "" {
		t.Fatal("local ZIP claimed repository")
	}
}
