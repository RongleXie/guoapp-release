package core

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

const moduleOriginFile = ".module-origin.json"

type moduleOrigin struct {
	StateID  string `json:"stateId"`
	IndexURL string `json:"indexUrl"`
	Manifest string `json:"manifest"`
	Code     string `json:"code"`
}

// Only locally generated metadata participates in installation. Package
// manifests and ZIP files cannot claim a repository on their own.
type modulePreparedOrigin struct {
	IndexURL string `json:"indexUrl"`
	Previous string `json:"previous"`
	Package  string `json:"package"`
}

func moduleDigest(raw []byte) string {
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:])
}

// Match Uri's percent normalization while keeping escaped separators inside a
// branch segment. RFC 3986 unreserved characters identify the same URL.
func normalizeModuleURLEscapes(value string) (string, error) {
	const digits = "0123456789ABCDEF"
	var result strings.Builder
	for i := 0; i < len(value); i++ {
		if value[i] != '%' {
			result.WriteByte(value[i])
			continue
		}
		if i+2 >= len(value) {
			return "", errors.New("模块仓库地址无效")
		}
		decoded, err := hex.DecodeString(value[i+1 : i+3])
		if err != nil {
			return "", errors.New("模块仓库地址无效")
		}
		b := decoded[0]
		if b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b >= '0' && b <= '9' || strings.ContainsRune("-._~", rune(b)) {
			result.WriteByte(b)
		} else {
			result.WriteByte('%')
			result.WriteByte(digits[b>>4])
			result.WriteByte(digits[b&15])
		}
		i += 2
	}
	return result.String(), nil
}

func normalizeModuleIndexURL(value string) (string, error) {
	value = strings.TrimSpace(value)
	parsed, err := url.Parse(value)
	if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" || strings.ContainsAny(value, " \t\r\n\\") {
		return "", errors.New("模块仓库地址无效")
	}
	parsed.Host = strings.ToLower(parsed.Host)
	escaped, err := normalizeModuleURLEscapes(parsed.EscapedPath())
	if err != nil {
		return "", err
	}
	decoded, err := url.PathUnescape(escaped)
	if err != nil {
		return "", errors.New("模块仓库地址无效")
	}
	parsed.Path, parsed.RawPath = decoded, escaped
	// URL resolution removes dot segments and preserves significant empty and
	// trailing segments, matching Dart's Uri normalization.
	parsed = parsed.ResolveReference(parsed)
	parsed.RawQuery, err = normalizeModuleURLEscapes(parsed.RawQuery)
	if err != nil {
		return "", err
	}
	host := parsed.Hostname()
	for _, proxy := range []string{"gh-proxy.org", "gh-proxy.com", "edgeone.gh-proxy.org", "ghfast.top"} {
		if host == proxy && strings.HasPrefix(parsed.Path, "/https://") {
			nested := parsed.Path[1:]
			if parsed.RawQuery != "" {
				nested += "?" + parsed.RawQuery
			}
			return normalizeModuleIndexURL(nested)
		}
	}
	parts := strings.Split(strings.TrimPrefix(parsed.EscapedPath(), "/"), "/")
	rawHost := "raw.githubusercontent.com"
	if parsed.Port() != "" {
		rawHost += ":" + parsed.Port()
	}
	if host == "github.com" && len(parts) >= 5 && (parts[2] == "blob" || parts[2] == "raw") {
		parts = append(parts[:2], parts[3:]...)
		parsed.Host = rawHost
	} else if (host == "cdn.jsdelivr.net" || host == "fastly.jsdelivr.net" || host == "testingcf.jsdelivr.net") && len(parts) >= 4 && parts[0] == "gh" {
		if at := strings.LastIndex(parts[2], "@"); at > 0 && at < len(parts[2])-1 {
			parts = append([]string{parts[1], parts[2][:at], parts[2][at+1:]}, parts[3:]...)
			parsed.Host = rawHost
		}
	}
	if parsed.Hostname() == "raw.githubusercontent.com" && len(parts) >= 6 && parts[2] == "refs" && parts[3] == "heads" {
		parts = append(parts[:2], parts[4:]...)
	}
	escaped = strings.Join(parts, "/")
	if strings.HasPrefix(parsed.Path, "/") {
		escaped = "/" + escaped
	}
	decoded, err = url.PathUnescape(escaped)
	if err != nil {
		return "", errors.New("模块仓库地址无效")
	}
	parsed.Path, parsed.RawPath, parsed.Fragment, parsed.RawFragment = decoded, escaped, "", ""
	if (parsed.Scheme == "https" && parsed.Port() == "443") || (parsed.Scheme == "http" && parsed.Port() == "80") {
		parsed.Host = parsed.Hostname()
		if strings.Contains(parsed.Host, ":") {
			parsed.Host = "[" + parsed.Host + "]"
		}
	}
	return parsed.String(), nil
}

func readModuleOrigin(directory string) moduleOrigin {
	raw, err := os.ReadFile(filepath.Join(directory, moduleOriginFile))
	var origin moduleOrigin
	if err != nil || json.Unmarshal(raw, &origin) != nil || origin.IndexURL == "" {
		return moduleOrigin{}
	}
	canonical, err := normalizeModuleIndexURL(origin.IndexURL)
	if err != nil || canonical != origin.IndexURL {
		return moduleOrigin{}
	}
	manifest, err := os.ReadFile(filepath.Join(directory, moduleManifest))
	if err != nil || moduleDigest(manifest) != origin.Manifest {
		return moduleOrigin{}
	}
	code, err := os.ReadFile(filepath.Join(directory, moduleEntry))
	if err != nil || moduleDigest(code) != origin.Code {
		return moduleOrigin{}
	}
	return origin
}

// Snapshot content and origin together, including unknown or broken old installs.
// A same-version replacement and an uninstall/reinstall are visible to previews.
func moduleInstallationSnapshot(directory string) string {
	info, err := os.Stat(directory)
	if errors.Is(err, os.ErrNotExist) {
		return ""
	}
	if err != nil {
		return "unreadable"
	}
	state := info.ModTime().String()
	for _, name := range []string{moduleManifest, moduleEntry, moduleOriginFile} {
		raw, err := os.ReadFile(filepath.Join(directory, name))
		if err != nil {
			state += "|missing"
		} else {
			state += "|" + moduleDigest(raw)
		}
	}
	return moduleDigest([]byte(state))
}

// Module ZIPs, indexed downloads and CatVod/IDJ previews share the same
// compare-and-swap metadata. Only the indexed download sets IndexURL.
func (engine *nativeEngine) completeModulePreview(info nativeModuleInfo, raw []byte, initial *string) (nativeModuleInfo, error) {
	loadedModules.Lock()
	defer loadedModules.Unlock()
	directory := filepath.Join(engine.downloader.moduleRoot(), info.ID)
	previous := moduleInstallationSnapshot(directory)
	if initial != nil {
		previous = *initial
	}
	info.Installed = previous != ""
	info.PreviousIndexURL = readModuleOrigin(directory).IndexURL
	if installed, err := readModuleManifest(directory); err == nil {
		info.Previous = installed.manifest.Version
	}
	metadata, err := json.Marshal(modulePreparedOrigin{IndexURL: info.IndexURL, Previous: previous, Package: moduleDigest(raw)})
	if err != nil {
		return nativeModuleInfo{}, err
	}
	folder := filepath.Join(engine.cacheDirectory, modulePackageFolder)
	if err := writeFileSync(filepath.Join(folder, info.Token+".json"), metadata, 0o600); err != nil {
		_ = os.Remove(filepath.Join(folder, info.Token+".zip"))
		return nativeModuleInfo{}, err
	}
	return info, nil
}
