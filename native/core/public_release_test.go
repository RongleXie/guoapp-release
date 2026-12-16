package core

import (
	"context"
	"testing"
)

func TestPublicPreviewUpdateIsolation(t *testing.T) {
	saveUpdateConfig(t)
	nativeUpdateServer, nativeProjectURL = "", ""
	if got := nativeEffectiveProjectURL(); got != "https://github.com/RongleXie/guoapp-release" {
		t.Fatalf("unexpected default project %q", got)
	}
	if len(nativeUpdateManifestServers()) != 0 || len(nativeUsageServers()) != 0 {
		t.Fatal("preview must not inherit an upstream app update or usage endpoint")
	}
	engine := &nativeEngine{}
	if update, err := engine.checkUpdate(context.Background(), "2.5.64+258"); err == nil || update.Available {
		t.Fatalf("expected disabled update channel, got %+v, %v", update, err)
	}
	if err := engine.reportUsage(context.Background(), "2.5.64+258"); err != nil {
		t.Fatal(err)
	}
}

func TestPublicPreviewModuleCloudIsolation(t *testing.T) {
	previousServer, previousKey := nativeModuleUpdateServer, nativeModuleUpdatePublicKey
	previousUpdate := nativeUpdateServer
	t.Cleanup(func() {
		nativeModuleUpdateServer, nativeModuleUpdatePublicKey = previousServer, previousKey
		nativeUpdateServer = previousUpdate
	})
	nativeModuleUpdateServer, nativeModuleUpdatePublicKey, nativeUpdateServer = "", "", ""
	if len(defaultModuleUpdateServers) != 0 {
		t.Fatalf("preview must not default to an upstream module source: %q", defaultModuleUpdateServers)
	}
	if servers := nativeModuleUpdateServers(); len(servers) != 0 {
		t.Fatalf("preview module cloud must be disabled by default, got %q", servers)
	}
	engine := &nativeEngine{}
	result, err := engine.updateBundledModules(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if result.Updated || len(result.Sources) != 0 {
		t.Fatalf("disabled module cloud must be a no-op, got %+v", result)
	}
}
