//go:build openharmony_compat

package core

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync/atomic"
	"testing"
	"time"
)

func harmonyRequest(t *testing.T, input nativeInput, dest any) {
	t.Helper()
	body, err := json.Marshal(input)
	if err != nil {
		t.Fatal(err)
	}
	var result struct {
		OK    bool
		Error string
		Data  json.RawMessage
	}
	if err := json.Unmarshal([]byte(NativeRequest(string(body))), &result); err != nil {
		t.Fatalf("%s response: %v", input.Action, err)
	}
	if !result.OK || result.Error != "" || string(result.Data) == "null" || len(result.Data) == 0 {
		t.Fatalf("%s failed: %+v", input.Action, result)
	}
	if err := json.Unmarshal(result.Data, dest); err != nil {
		t.Fatalf("%s data: %v", input.Action, err)
	}
}

func TestHarmonySourceRoundTrip(t *testing.T) {
	isolateHarmonyEngine(t)
	const source = "ohosfixture"
	const payload = "fixture-media-content"
	var offline atomic.Bool
	var failures atomic.Int32
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog":
			if r.URL.Query().Get("page") != "1" {
				http.Error(w, "wrong page", 400)
				return
			}
			io.WriteString(w, `{"id":"first","title":"列表样例"}`)
		case "/search":
			if r.URL.Query().Get("q") != "测试 & 1" {
				http.Error(w, "wrong query", 400)
				return
			}
			if offline.Load() {
				failures.Add(1)
				http.Error(w, "temporary failure", http.StatusBadGateway)
				return
			}
			io.WriteString(w, `{"id":"match","title":"搜索结果"}`)
		case "/detail/match":
			io.WriteString(w, `{"id":"match","title":"搜索结果","episode":1}`)
		case "/video/1.mp4":
			w.Header().Set("Content-Type", "video/mp4")
			io.WriteString(w, payload)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(origin.Close)
	var init struct{ Standalone bool }
	harmonyRequest(t, nativeInput{Action: "initialize", Directory: t.TempDir(), Cache: t.TempDir()}, &init)
	if !init.Standalone {
		t.Fatal("expected standalone engine")
	}
	// 模块仅声明域名。只在隔离引擎的测试传输层将它映射到本机服务。
	const fixtureHost = "ohosfixture.example.com"
	nativeState.Lock()
	client := nativeState.engine.downloader.client
	nativeState.Unlock()
	client.Transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if r.URL.Scheme != "http" || r.URL.Host != fixtureHost {
			return nil, fmt.Errorf("unexpected fixture URL: %s", r.URL)
		}
		local := r.Clone(r.Context())
		local.URL.Host = origin.Listener.Addr().String()
		return origin.Client().Transport.RoundTrip(local)
	})
	file := testModulePackage(t, "", map[string]string{
		moduleManifest: fmt.Sprintf(`{"id":"ohosfixture","name":"本地样例","runtime":"js","api":1,"version":"1.0.0","adult":false,"hosts":[%q],"capabilities":["search"]}`, fixtureHost),
		moduleEntry: fmt.Sprintf(`
const origin = %q;
function get(path) { return JSON.parse(host.fetch({url:origin + path}).body); }
function drama(row) { return {id:host.dramaId(row.id), source:host.source, sourceId:row.id, title:row.title}; }
module.exports = {
 categories() { return []; },
 catalogPage(page) { return {items:[drama(get("/catalog?page="+page))],hasMore:false}; },
 search(page, query) { return {items:[drama(get("/search?q="+encodeURIComponent(query)))],hasMore:false}; },
 detail(id) {
   const row = get("/detail/"+id);
   return {drama:drama(row),chapters:[{id:host.chapterId(id,String(row.episode)), source:host.source,currentEpisode:row.episode,title:"第一集"}]};
 },
 resolveMedia(task) { return {url:origin+"/video/"+task.chapter.currentEpisode+".mp4",quality:720}; }
};`, "http://"+fixtureHost),
	})
	var preview nativeModuleInfo
	harmonyRequest(t, nativeInput{Action: "prepareModule", File: file}, &preview)
	if preview.ID != source || preview.Token == "" || preview.Installed {
		t.Fatalf("unexpected preview for %q", preview.ID)
	}
	var installed struct {
		Source  string
		Sources []nativeSourceInfo
	}
	harmonyRequest(t, nativeInput{Action: "installModule", Token: preview.Token}, &installed)
	t.Cleanup(func() { harmonyRequest(t, nativeInput{Action: "uninstallModule", Source: source}, &struct{}{}) })
	available := false
	for _, s := range installed.Sources {
		if s.ID == source {
			available = s.Available && s.Search
		}
	}
	if installed.Source != source || !available {
		t.Fatal("module is not registered for search")
	}
	var list nativeCatalogResult
	harmonyRequest(t, nativeInput{Action: "catalog", Source: source, Page: 1}, &list)
	if len(list.Items) != 1 || list.Items[0].ID != source+":first" || list.Items[0].Title != "列表样例" || list.HasMore {
		t.Fatalf("catalog: %+v", list)
	}
	search := nativeInput{Action: "catalog", Source: source, Page: 1, Query: "测试 & 1"}
	offline.Store(true)
	body, err := json.Marshal(search)
	if err != nil {
		t.Fatal(err)
	}
	var failure nativeEnvelope
	if err := json.Unmarshal([]byte(NativeRequest(string(body))), &failure); err != nil || failure.OK || failure.Error == "" || failure.Data != nil || failures.Load() == 0 {
		t.Fatalf("expected network failure: %+v, %v", failure, err)
	}
	offline.Store(false)
	var reset bool
	harmonyRequest(t, nativeInput{Action: "resetNetwork"}, &reset)
	var found nativeCatalogResult
	harmonyRequest(t, search, &found)
	if !reset || found.LocalSearch || len(found.Items) != 1 || found.Items[0].ID != source+":match" || found.Items[0].Title != "搜索结果" {
		t.Fatalf("search: %+v", found)
	}
	var detail struct {
		Drama    LibraryDrama
		Chapters []Chapter
	}
	harmonyRequest(t, nativeInput{Action: "detail", Drama: found.Items[0]}, &detail)
	if detail.Drama.ID != found.Items[0].ID || detail.Drama.Episodes != 1 || len(detail.Chapters) != 1 || detail.Chapters[0].ID != source+":match:1" {
		t.Fatalf("detail: %+v", detail)
	}
	var plan nativePlan
	harmonyRequest(t, nativeInput{Action: "resolve", Drama: detail.Drama, Chapter: detail.Chapters[0], Sequence: 1, Quality: 720}, &plan)
	t.Cleanup(func() {
		var released bool
		harmonyRequest(t, nativeInput{Action: "release", Session: plan.Session}, &released)
		if !released {
			t.Error("session release failed")
		}
	})
	address, err := url.Parse(plan.URL)
	if err != nil || address.Hostname() != "127.0.0.1" || address.Host == origin.Listener.Addr().String() || plan.Session == "" || plan.Quality != 720 || plan.Local {
		t.Fatal("invalid loopback playback plan")
	}
	player := http.Client{Timeout: 5 * time.Second}
	resp, err := player.Get(plan.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, int64(len(payload)+1)))
	if err != nil || resp.StatusCode != http.StatusOK || string(data) != payload {
		t.Fatalf("playback proxy: status=%d, data=%q, err=%v", resp.StatusCode, data, err)
	}
}
