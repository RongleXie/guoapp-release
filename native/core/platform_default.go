//go:build !openharmony_compat

package core

import "runtime"

const AppPlatform = runtime.GOOS
