// bore-auth sits beside frps and does two jobs.
//
//   - /tunnels publishes the handful of fields the dashboard renders, so the
//     frps admin API never has to be reachable from the internet. That API is
//     unauthenticated and can delete proxies.
//   - /.auth/check decides, per request, whether a tunnel needs a sign-in. A
//     tunnel started with `bore --auth` is gated; every other tunnel is not.
//
// It does not implement sign-in itself. Upstream's version speaks OAuth to
// Indiko; this host already runs Authentik with an embedded forward-auth
// outpost, and every other protected service on it goes through that outpost.
// A second identity provider would mean a second session cookie and a second
// place to revoke access, so a gated tunnel is delegated to the outpost
// instead: bore-auth decides *whether* to ask, Authentik decides *who* it is.
package main

import (
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

type Config struct {
	ListenAddr string
	FrpsAPIURL string
	// The Authentik embedded outpost's Traefik endpoint, called as a
	// subrequest for gated tunnels.
	OutpostURL string
	// The tunnel domain, without a leading dot: tunnels are its subdomains.
	BaseDomain string
	// The dashboard page, served at /. Empty means no dashboard. It is a path
	// rather than an embedded file so the page stays beside the Nix module
	// that configures it and can be edited without rebuilding this.
	DashboardFile string
}

var config Config

func main() {
	config = Config{
		ListenAddr: getEnv("LISTEN_ADDR", "127.0.0.1:8401"),
		FrpsAPIURL: getEnv("FRPS_API_URL", "http://127.0.0.1:7400"),
		OutpostURL: getEnv("OUTPOST_URL", "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik"),
		BaseDomain: getEnv("BASE_DOMAIN", ""),

		DashboardFile: getEnv("DASHBOARD_FILE", ""),
	}

	if config.BaseDomain == "" {
		log.Fatal("BASE_DOMAIN is required: without it no host can be recognised as a tunnel")
	}

	// What exists and what is gated, learned from frps as it happens.
	proxies := newRegistry()
	go proxies.sync()

	// What the status page shows. Separate on purpose: if this falls behind,
	// the dashboard is stale and nothing else is affected.
	status := &statusCache{}
	go status.run()

	http.HandleFunc("/.frp/hook", proxies.handleHook)
	http.HandleFunc("/.auth/check", proxies.handleAuthCheck)
	http.HandleFunc("/tunnels", status.handle)
	http.HandleFunc("/healthz", handleHealthz)
	http.HandleFunc("/", handleDashboard)

	server := &http.Server{
		Addr:              config.ListenAddr,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	log.Printf("bore-auth listening on %s for *.%s", config.ListenAddr, config.BaseDomain)
	log.Fatal(server.ListenAndServe())
}

func handleHealthz(w http.ResponseWriter, _ *http.Request) {
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte("ok"))
}

// handleDashboard serves the status page. This is the catch-all route, so it
// answers 404 for anything that is not the page itself; without that check any
// path would render the dashboard.
func handleDashboard(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" || config.DashboardFile == "" {
		http.NotFound(w, r)
		return
	}
	http.ServeFile(w, r, config.DashboardFile)
}

// outpostClient has a deadline and never follows redirects. Both matter: a
// hung Authentik must not wedge every auth check, and the 302 to the login
// page is the answer we want to pass back, not something to chase.
var outpostClient = &http.Client{
	Timeout: 10 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

// Headers that belong to one hop and must not be forwarded. RFC 9110 §7.6.1.
var hopByHop = map[string]bool{
	"Connection":          true,
	"Keep-Alive":          true,
	"Proxy-Authenticate":  true,
	"Proxy-Authorization": true,
	"Te":                  true,
	"Trailer":             true,
	"Transfer-Encoding":   true,
	"Upgrade":             true,
}

// delegateToOutpost asks Authentik whether this visitor may proceed, and
// answers Traefik with whatever Authentik said.
//
// Traefik's forwardAuth treats a 2xx as "allow" and returns anything else to
// the browser verbatim, so passing the outpost's redirect straight through is
// what sends an unauthenticated visitor to the login page. The X-Forwarded-*
// headers Traefik already set describe the original request, which is how the
// outpost knows where to send them back to afterwards.
func delegateToOutpost(w http.ResponseWriter, r *http.Request) {
	req, err := http.NewRequestWithContext(r.Context(), http.MethodGet, config.OutpostURL, nil)
	if err != nil {
		log.Printf("outpost request: %v", err)
		http.Error(w, "auth backend unavailable", http.StatusBadGateway)
		return
	}

	// Copy the request wholesale rather than picking headers out: the outpost
	// reads the Cookie, the X-Forwarded-* set, and its own headers, and the
	// exact list has changed between Authentik releases.
	for name, values := range r.Header {
		if hopByHop[http.CanonicalHeaderKey(name)] {
			continue
		}
		for _, v := range values {
			req.Header.Add(name, v)
		}
	}

	resp, err := outpostClient.Do(req)
	if err != nil {
		// Fail closed. An outpost we cannot reach is not permission to enter.
		log.Printf("outpost check failed: %v", err)
		http.Error(w, "auth backend unavailable", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	for name, values := range resp.Header {
		if hopByHop[http.CanonicalHeaderKey(name)] {
			continue
		}
		for _, v := range values {
			w.Header().Add(name, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	// The body only matters on a denial, where Authentik may render a page.
	if _, err := io.Copy(w, resp.Body); err != nil {
		log.Printf("outpost response copy: %v", err)
	}
}

// extractSubdomain returns the tunnel name in a host, or "" when the host is
// the base domain itself or something else entirely.
func extractSubdomain(host string) string {
	host = strings.Split(host, ":")[0]
	if !strings.HasSuffix(host, config.BaseDomain) {
		return ""
	}
	subdomain := strings.TrimSuffix(host, "."+config.BaseDomain)
	if subdomain == host || subdomain == "" {
		return ""
	}
	return subdomain
}

func getEnv(key, defaultVal string) string {
	if val := os.Getenv(key); val != "" {
		return val
	}
	return defaultVal
}
