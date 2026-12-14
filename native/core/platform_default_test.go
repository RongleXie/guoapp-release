//go:build !openharmony_compat

package core

import (
	"runtime"
	"testing"
)

func TestDefaultPlatform(t *testing.T) {
	if AppPlatform != runtime.GOOS {
		t.Fatalf("got %s, want %s", AppPlatform, runtime.GOOS)
	}
}
