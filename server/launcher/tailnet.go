package main

import (
	"context"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"

	"tailscale.com/ipn"
	"tailscale.com/tsnet"
)

// Tailscale runs inside this program (no Tailscale app, no administrator
// rights). The server joins your private network as "myna-server" and listens
// only there; requests are passed to the Python worker on this computer.

// workerProxy passes requests to the worker on whatever port it was given
// this run (see ports.go), read at each request.
func workerProxy() *httputil.ReverseProxy {
	return &httputil.ReverseProxy{Rewrite: func(r *httputil.ProxyRequest) {
		target, _ := url.Parse("http://127.0.0.1:" + currentWorkerPort())
		r.SetURL(target)
		r.Out.Host = r.In.Host
		r.SetXForwarded()
	}}
}

func runTailnet(ctx context.Context, st *status, settings *launcherSettings) {
	server := &tsnet.Server{
		Dir:      sub("tsnet"),
		Hostname: "myna-server",
		UserLogf: func(format string, args ...any) { st.logf("tailscale: "+format, args...) },
		Logf:     func(string, ...any) {},
	}
	defer server.Close()

	st.set(func(s *status) { s.Tailnet = "Starting" })
	local, err := server.LocalClient()
	if err != nil {
		st.set(func(s *status) { s.Tailnet = "Could not start: " + err.Error() })
		return
	}

	// Follow sign-in state: the first run needs you to sign in once, in a
	// browser; after that the identity is remembered in the tsnet folder.
	go func() {
		watcher, err := local.WatchIPNBus(ctx, ipn.NotifyInitialState)
		if err != nil {
			return
		}
		defer watcher.Close()
		opened := false
		for {
			notice, err := watcher.Next()
			if err != nil {
				return
			}
			if notice.BrowseToURL != nil && *notice.BrowseToURL != "" {
				link := *notice.BrowseToURL
				st.set(func(s *status) { s.LoginURL = link; s.Tailnet = "Sign in needed" })
				if !opened {
					opened = true
					showWindow()
				}
			}
			if notice.State != nil {
				switch *notice.State {
				case ipn.NeedsLogin:
					st.set(func(s *status) { s.Tailnet = "Sign in needed" })
				case ipn.Running:
					st.set(func(s *status) { s.Tailnet = "Connected"; s.LoginURL = "" })
				}
			}
		}
	}()

	state, err := server.Up(ctx) // waits here until signed in
	if err != nil {
		st.set(func(s *status) { s.Tailnet = "Could not connect: " + err.Error() })
		return
	}
	ip4, _ := server.TailscaleIPs()
	name := strings.TrimSuffix(state.Self.DNSName, ".")
	st.set(func(s *status) {
		s.Tailnet = "Connected"
		s.LoginURL = ""
		s.TailnetIP = ip4.String()
		s.TailnetName = name
	})
	st.logf("On your private network as %s (%s).", name, ip4)

	// The Omi app can transcribe through this server: it streams audio to a
	// wss:// URL, so that endpoint needs a real certificate. Serve it on this
	// same Tailscale node's :443 — on the private network only by default, or
	// out to the internet (Funnel) when switched on. It carries nothing but
	// the secret-protected /stt path.
	go serveOmi(ctx, server, st, settings)

	listener, err := server.Listen("tcp", ":80")
	if err != nil {
		st.set(func(s *status) { s.Tailnet = "Could not listen: " + err.Error() })
		return
	}
	proxy := workerProxy()
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Only devices signed in to this same private network get through; the
		// worker then checks the pairing token as well.
		if _, err := local.WhoIs(r.Context(), r.RemoteAddr); err != nil {
			http.Error(w, "not on this private network", http.StatusForbidden)
			return
		}
		proxy.ServeHTTP(w, r)
	})
	httpServer := &http.Server{Handler: handler}
	go func() {
		<-ctx.Done()
		_ = httpServer.Close()
	}()
	_ = httpServer.Serve(listener)
}

// runLAN answers devices on the home network too, unless switched off. Only
// private addresses are served, and the pairing token is still required.
func runLAN(ctx context.Context, st *status) {
	listener, err := net.Listen("tcp", ":"+lanPort)
	if err != nil {
		st.logf("Home-network listener failed: %v", err)
		return
	}
	proxy := workerProxy()
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		ip := net.ParseIP(host)
		if ip == nil || !(ip.IsPrivate() || ip.IsLoopback()) {
			http.Error(w, "home network only", http.StatusForbidden)
			return
		}
		proxy.ServeHTTP(w, r)
	})
	httpServer := &http.Server{Handler: handler}
	go func() {
		<-ctx.Done()
		_ = httpServer.Close()
	}()
	st.set(func(s *status) { s.LANAddress = lanIP() })
	_ = httpServer.Serve(listener)
}

// serveOmi runs the Omi transcription endpoint over HTTPS on this Tailscale
// node. With Funnel off (the default) it is reachable only from your own
// Tailscale network, with nothing exposed to the internet; with Funnel on it
// is reachable from the internet too, still only at the secret /stt path.
func serveOmi(ctx context.Context, server *tsnet.Server, st *status, settings *launcherSettings) {
	var listener net.Listener
	var err error
	port := ""
	if settings.Funnel {
		// Funnel is limited to these three ports. This node is created and used
		// only by Myna, so :443 is normally free; the others are a fallback.
		for _, addr := range []string{":443", ":8443", ":10000"} {
			if listener, err = server.ListenFunnel("tcp", addr); err == nil {
				if addr != ":443" {
					port = addr[1:]
				}
				break
			}
		}
	} else {
		listener, err = server.ListenTLS("tcp", ":443")
	}
	if err != nil {
		st.set(func(s *status) { s.OmiState = "Couldn't start: " + err.Error() })
		st.logf("Omi endpoint could not start: %v", err)
		return
	}
	defer listener.Close()

	httpServer := &http.Server{Handler: omiOnly(workerProxy())}
	go func() {
		<-ctx.Done()
		_ = httpServer.Close()
	}()
	where := "On your private network only — nothing is exposed to the internet"
	if settings.Funnel {
		where = "On the internet through Funnel, protected by the secret"
	}
	st.set(func(s *status) { s.OmiState = where; s.OmiPort = port })
	st.logf("Omi transcription endpoint ready (%s).", where)
	_ = httpServer.Serve(listener)
}

// omiOnly passes only the Omi transcription path to the worker and hides
// everything else, so this listener reveals nothing but the secret-protected
// endpoint even when it is exposed to the internet.
func omiOnly(proxy http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stt" || strings.HasPrefix(r.URL.Path, "/stt/") {
			proxy.ServeHTTP(w, r)
			return
		}
		http.NotFound(w, r)
	})
}

// lanIP is this computer's address on the home network, for the pairing link.
func lanIP() string {
	conn, err := net.Dial("udp", "192.168.255.255:9")
	if err != nil {
		return ""
	}
	defer conn.Close()
	if addr, ok := conn.LocalAddr().(*net.UDPAddr); ok && addr.IP.IsPrivate() {
		return addr.IP.String()
	}
	return ""
}
