package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func init() {
	config.BaseDomain = "tun.hogwarts.channel"
}

// withOutpost points the delegation at a stub standing in for Authentik and
// returns the requests it received.
func withOutpost(t *testing.T, handler http.HandlerFunc) *[]*http.Request {
	t.Helper()
	var seen []*http.Request
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen = append(seen, r.Clone(r.Context()))
		handler(w, r)
	}))
	t.Cleanup(srv.Close)

	previous := config.OutpostURL
	config.OutpostURL = srv.URL
	t.Cleanup(func() { config.OutpostURL = previous })
	return &seen
}

// denyingOutpost behaves like Authentik with no valid session.
func denyingOutpost(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Location", "https://a.hogwarts.dev/flows/login/")
	w.WriteHeader(http.StatusFound)
}

// allowingOutpost behaves like Authentik with a signed-in visitor.
func allowingOutpost(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("X-authentik-username", "jsp")
	w.WriteHeader(http.StatusOK)
}

func TestExtractSubdomain(t *testing.T) {
	for _, tc := range []struct {
		in, want string
	}{
		{"myapp.tun.hogwarts.channel", "myapp"},
		{"myapp.tun.hogwarts.channel:443", "myapp"},
		{"tun.hogwarts.channel", ""},
		{"evil.example", ""},
		// A suffix match alone is not enough: this host is not ours.
		{"tun.hogwarts.channel.evil.example", ""},
	} {
		if got := extractSubdomain(tc.in); got != tc.want {
			t.Errorf("extractSubdomain(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestIsGated(t *testing.T) {
	if isGated(map[string]string{"labels": "dev"}) {
		t.Error("a tunnel with no auth metadata must be public")
	}
	if !isGated(map[string]string{"auth": "authentik"}) {
		t.Error("auth metadata must gate the tunnel")
	}
	// Any value gates, so the provider can be renamed without a code change.
	if !isGated(map[string]string{"auth": "indiko"}) {
		t.Error("any non-empty auth value must gate the tunnel")
	}
}

// check drives handleAuthCheck the way Traefik's forwardAuth does.
func check(r *registry, host string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, "/.auth/check", nil)
	req.Header.Set("X-Forwarded-Host", host)
	w := httptest.NewRecorder()
	r.handleAuthCheck(w, req)
	return w
}

func TestAuthCheckFailsClosedBeforeSync(t *testing.T) {
	r := newRegistry() // not synced
	if got := check(r, "anything.tun.hogwarts.channel").Code; got != http.StatusServiceUnavailable {
		t.Errorf("before sync: got %d, want 503; an unsynced registry must not let traffic through", got)
	}
}

func TestAuthCheckGating(t *testing.T) {
	withOutpost(t, denyingOutpost)

	r := newRegistry()
	r.synced = true
	r.add(tunnel{name: "open", subdomain: "open"})
	r.add(tunnel{name: "shut", subdomain: "shut", gated: true})

	if got := check(r, "open.tun.hogwarts.channel").Code; got != http.StatusOK {
		t.Errorf("ungated tunnel: got %d, want 200", got)
	}
	if got := check(r, "shut.tun.hogwarts.channel").Code; got != http.StatusFound {
		t.Errorf("gated tunnel without a session: got %d, want Authentik's redirect", got)
	}
	// No proxy claims this, so frps will answer with its 404.
	if got := check(r, "nothere.tun.hogwarts.channel").Code; got != http.StatusOK {
		t.Errorf("unclaimed subdomain: got %d, want 200", got)
	}
	if got := check(r, "tun.hogwarts.channel").Code; got != http.StatusOK {
		t.Errorf("base domain: got %d, want 200", got)
	}
}

// An ungated tunnel must not cost a subrequest, and the outpost must not learn
// about traffic it is not protecting.
func TestUngatedTunnelNeverCallsOutpost(t *testing.T) {
	seen := withOutpost(t, allowingOutpost)

	r := newRegistry()
	r.synced = true
	r.add(tunnel{name: "open", subdomain: "open"})

	check(r, "open.tun.hogwarts.channel")
	if len(*seen) != 0 {
		t.Errorf("outpost called %d times for a public tunnel, want 0", len(*seen))
	}
}

func TestGatedTunnelPassesOutpostVerdictThrough(t *testing.T) {
	seen := withOutpost(t, allowingOutpost)

	r := newRegistry()
	r.synced = true
	r.add(tunnel{name: "shut", subdomain: "shut", gated: true})

	req := httptest.NewRequest(http.MethodGet, "/.auth/check", nil)
	req.Header.Set("X-Forwarded-Host", "shut.tun.hogwarts.channel")
	req.Header.Set("X-Forwarded-Uri", "/admin")
	req.Header.Set("Cookie", "authentik_session=abc")
	w := httptest.NewRecorder()
	r.handleAuthCheck(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("signed-in visitor: got %d, want 200", w.Code)
	}
	// Traefik copies these on to the tunnel, so they must survive the hop.
	if got := w.Header().Get("X-authentik-username"); got != "jsp" {
		t.Errorf("identity header: got %q, want jsp", got)
	}
	if len(*seen) != 1 {
		t.Fatalf("outpost called %d times, want 1", len(*seen))
	}
	// The outpost decides where to send the visitor back to from these.
	fwd := (*seen)[0]
	if got := fwd.Header.Get("X-Forwarded-Host"); got != "shut.tun.hogwarts.channel" {
		t.Errorf("X-Forwarded-Host not forwarded: got %q", got)
	}
	if got := fwd.Header.Get("X-Forwarded-Uri"); got != "/admin" {
		t.Errorf("X-Forwarded-Uri not forwarded: got %q", got)
	}
	if got := fwd.Header.Get("Cookie"); got != "authentik_session=abc" {
		t.Errorf("Cookie not forwarded: got %q", got)
	}
}

// An outpost that cannot be reached is not permission to enter.
func TestOutpostUnreachableFailsClosed(t *testing.T) {
	previous := config.OutpostURL
	config.OutpostURL = "http://127.0.0.1:1/nope"
	t.Cleanup(func() { config.OutpostURL = previous })

	r := newRegistry()
	r.synced = true
	r.add(tunnel{name: "shut", subdomain: "shut", gated: true})

	if got := check(r, "shut.tun.hogwarts.channel").Code; got != http.StatusBadGateway {
		t.Errorf("unreachable outpost: got %d, want 502", got)
	}
}

// TestHookLifecycle is the contract with frps: a proxy appears when it is
// created and is gone when it closes.
func TestHookLifecycle(t *testing.T) {
	withOutpost(t, denyingOutpost)

	r := newRegistry()
	r.synced = true

	post := func(op, body string) {
		req := httptest.NewRequest(http.MethodPost, "/.frp/hook?op="+op, strings.NewReader(body))
		w := httptest.NewRecorder()
		r.handleHook(w, req)

		if w.Code != http.StatusOK {
			t.Fatalf("%s: got %d", op, w.Code)
		}
		var resp hookResponse
		if err := json.NewDecoder(w.Body).Decode(&resp); err != nil {
			t.Fatalf("%s: %v", op, err)
		}
		if resp.Reject || !resp.Unchange {
			t.Errorf("%s: got %+v, want an unchanged accept", op, resp)
		}
	}

	// The payload frps sends; "metas" is msg.NewProxy's tag for the proxy's
	// metadatas, which is where the bore CLI puts auth.
	post("NewProxy", `{"content":{"proxy_name":"myapp","proxy_type":"http",
		"subdomain":"myapp","metas":{"auth":"authentik","labels":"dev"}}}`)

	if got := check(r, "myapp.tun.hogwarts.channel").Code; got != http.StatusFound {
		t.Errorf("after NewProxy: got %d, want the gate to be up", got)
	}

	post("CloseProxy", `{"content":{"proxy_name":"myapp"}}`)

	if got := check(r, "myapp.tun.hogwarts.channel").Code; got != http.StatusOK {
		t.Errorf("after CloseProxy: got %d, want the tunnel to be gone", got)
	}
}

func TestHookIgnoresOtherOps(t *testing.T) {
	r := newRegistry()
	req := httptest.NewRequest(http.MethodPost, "/.frp/hook?op=Ping", strings.NewReader(`{"content":{}}`))
	w := httptest.NewRecorder()
	r.handleHook(w, req)

	if w.Code != http.StatusOK {
		t.Errorf("Ping: got %d, want 200; refusing an op we ignore would block clients", w.Code)
	}
}
