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
	if len(nativeUpdateServers()) != 0 || nativeReleaseAssetName("1", AppPlatform, "arm64", false) != "" {
		t.Fatal("unexpected update channel")
	}
	site := catvodSite{Type: 3, API: "https://example.org/site.py"}
	classifyCatvodSite(&site, nil)
	if site.Supported {
		t.Fatal("Python requires a separate runtime")
	}
}

func TestHarmonyCoreInitialize(t *testing.T) {
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = nil
	nativeState.Unlock()
	defer func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	}()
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
