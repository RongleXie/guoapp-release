package core

import (
	"net/http"
	"strings"
	"testing"
)

func TestSystemProxyBypassRoutes(t *testing.T) {
	const httpProxy = "http://proxy.test:8080"
	const httpsProxy = "http://proxy.test:8443"
	for _, tc := range []struct {
		name       string
		exclusions []string
		target     string
		harmony    bool
		other      bool
	}{
		{"no exclusions", nil, "https://ample.com", false, false},
		{"exact host", []string{"ample.com"}, "http://AMPLE.com:80/test", true, true},
		{"subdomain", []string{"AMPLE.com"}, "https://www.ample.com:443", true, false},
		{"wrong label boundary", []string{"ample.com"}, "https://www.example.com", false, false},
		{"wrong suffix", []string{"ample.com"}, "https://ample.com.org", false, false},
		{"scheme ignored", []string{" HTTPS://AmPle.com "}, "http://ample.com", true, false},
		{"scheme and subdomain", []string{"http://ample.com"}, "https://a.b.ample.com", true, false},
		{"one star", []string{"*"}, "https://example.com", true, true},
		{"stars only", []string{"*", "*"}, "https://example.com", true, true},
		{"mixed star", []string{"*", "ample.com"}, "https://example.com", false, true},
		{"mixed domain", []string{"*", "ample.com"}, "https://www.ample.com", true, true},
		{"glob", []string{"*.ample.com"}, "https://www.ample.com", false, true},
		{"local alias", []string{"<local>"}, "https://printer", false, true},
		{"IPv4", []string{"192.0.2.9"}, "https://192.0.2.9:8443", true, true},
		{"IPv4 suffix", []string{"0.2.9"}, "https://192.0.2.9", false, false},
		{"IP is not a domain", []string{"192.0.2.9"}, "https://host.192.0.2.9", false, false},
		{"IPv6", []string{"https://[2001:db8::1]"}, "https://[2001:db8::1]:443", true, false},
		{"IPv6 exact", []string{"2001:db8::1"}, "https://[2001:db8::2]", false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router := &proxyRouter{mode: "auto", systemOverride: true, system: nativeSystemProxy{
				HTTP: httpProxy, HTTPS: httpsProxy, Bypass: tc.exclusions,
			}}
			request, err := http.NewRequest(http.MethodGet, tc.target, nil)
			if err != nil {
				t.Fatal(err)
			}
			got, err := router.proxy(request)
			if err != nil {
				t.Fatal(err)
			}
			direct := tc.other
			if AppPlatform == "ohos" {
				direct = tc.harmony
			}
			if direct {
				if got != nil {
					t.Fatalf("expected direct, got %v", got)
				}
				return
			}
			want := httpProxy
			if request.URL.Scheme == "https" {
				want = httpsProxy
			}
			if got == nil || got.String() != want {
				t.Fatalf("expected %s, got %v", want, got)
			}
		})
	}
}

func TestSystemProxyPACOnly(t *testing.T) {
	router := &proxyRouter{mode: "auto", systemOverride: true, system: nativeSystemProxy{PAC: true}}
	request, err := http.NewRequest(http.MethodGet, "https://example.com", nil)
	if err != nil {
		t.Fatal(err)
	}
	if got, err := router.proxy(request); got != nil || err == nil || !strings.Contains(err.Error(), "手动代理或选择直连") {
		t.Fatalf("PAC-only route: got %v, err %v", got, err)
	}
}
