//go:build openharmony_compat

package core

import (
	"encoding/json"
	"testing"
)

func TestHarmonyPlatform(t *testing.T) {
	if AppPlatform != "ohos" || mihomoSupported() || len(mihomoAssetPrefixes()) != 0 {
		t.Fatal("unexpected HarmonyOS platform or kernel support")
	}
	if len(nativeConfiguredUpdateServers()) != 0 || len(nativeUpdateManifestServers()) != 0 || len(nativeUsageServers()) != 0 || nativeReleaseAssetName("1", AppPlatform, "arm64", false) != "" {
		t.Fatal("unexpected update channel")
	}
	site := catvodSite{Type: 3, API: "https://example.org/site.py"}
	classifyCatvodSite(&site, nil)
	if site.Supported {
		t.Fatal("Python requires a separate runtime")
	}
}

func isolateHarmonyEngine(t *testing.T) {
	t.Helper()
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = nil
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		engine := nativeState.engine
		nativeState.engine = previous
		nativeState.Unlock()
		if engine != nil && engine.stream != nil && engine.stream.server != nil {
			_ = engine.stream.server.Close()
		}
	})
}

func TestHarmonyCoreInitialize(t *testing.T) {
	isolateHarmonyEngine(t)
	input, err := json.Marshal(nativeInput{Action: "initialize", Directory: t.TempDir(), Cache: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	var response nativeEnvelope
	for _, request := range []string{string(input), `{"action":"resourceSettings"}`} {
		response = nativeEnvelope{}
		raw := NativeRequest(request)
		if err := json.Unmarshal([]byte(raw), &response); err != nil || !response.OK || response.Data == nil {
			t.Fatalf("unexpected response %s", raw)
		}
	}
}
