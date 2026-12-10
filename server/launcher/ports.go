package main

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Ports on this computer. The old fixed ports (8787, 8788, 8789) clashed with
// other programs, so:
//   - the worker takes any free port the system hands out, fresh each start,
//     reachable only from this computer;
//   - the window and the home-network listener use uncommon defaults, which
//     launcher.json can change ("window_port", "home_network_port");
//   - if another program already holds the window port, the next few ports
//     are tried, and the one in use is written to window-port so the window
//     can find it.
// None of this touches the private network: the phone reaches the server
// over Tailscale on port 80 there, which no program on this computer shares.
const (
	defaultWindowPort  = 47821
	defaultNetworkPort = 47823
	windowPortTries    = 10
	identityPath       = "/myna-server-id"
	identityAnswer     = "myna-server"
)

var (
	uiPort  = strconv.Itoa(defaultWindowPort)
	lanPort = strconv.Itoa(defaultNetworkPort)

	workerPortMu sync.Mutex
	workerPort   string
)

func statusURL() string { return "http://127.0.0.1:" + uiPort + "/" }

// applyPortSettings takes the ports from launcher.json, if set.
func applyPortSettings(s launcherSettings) {
	if valid(s.WindowPort) {
		uiPort = strconv.Itoa(s.WindowPort)
	}
	if valid(s.NetworkPort) {
		lanPort = strconv.Itoa(s.NetworkPort)
	}
}

func valid(port int) bool { return port > 1024 && port < 65536 && port != 8999 }

func setWorkerPort(port string) {
	workerPortMu.Lock()
	workerPort = port
	workerPortMu.Unlock()
}

func currentWorkerPort() string {
	workerPortMu.Lock()
	defer workerPortMu.Unlock()
	return workerPort
}

// freeLocalPort asks the system for a port no program is using.
func freeLocalPort() (string, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", err
	}
	defer l.Close()
	_, port, err := net.SplitHostPort(l.Addr().String())
	return port, err
}

// isMynaServer reports whether a Myna Server answers on port.
func isMynaServer(port string) bool {
	client := http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get("http://127.0.0.1:" + port + identityPath)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64))
	return resp.StatusCode == http.StatusOK && strings.TrimSpace(string(body)) == identityAnswer
}

// claimWindowPort opens the window's port. running is true when another Myna
// Server already holds it (this copy then just shows that server's window).
// A port held by any other program is skipped for the next free one.
func claimWindowPort(afterUpdate bool) (listener net.Listener, running bool) {
	first, _ := strconv.Atoi(uiPort)
	for i := 0; i < windowPortTries; i++ {
		port := strconv.Itoa(first + i)
		l, err := net.Listen("tcp", "127.0.0.1:"+port)
		// Right after an update the previous copy is still letting go of the
		// port; wait for it rather than mistake it for a running server.
		for tries := 0; err != nil && afterUpdate && tries < 40 && isMynaServer(port); tries++ {
			time.Sleep(250 * time.Millisecond)
			l, err = net.Listen("tcp", "127.0.0.1:"+port)
		}
		if err == nil {
			uiPort = port
			_ = os.MkdirAll(home(), 0o700)
			_ = os.WriteFile(sub("window-port"), []byte(port), 0o600)
			return l, false
		}
		if isMynaServer(port) {
			uiPort = port
			return nil, true
		}
	}
	// Every port tried is held by something else: let the system pick one.
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(fmt.Sprintf("no free port for the window: %v", err))
	}
	_, port, _ := net.SplitHostPort(l.Addr().String())
	uiPort = port
	_ = os.WriteFile(sub("window-port"), []byte(port), 0o600)
	return l, false
}

// findRunningWindowPort points the window at the port the running server
// wrote, when it is a Myna Server.
func findRunningWindowPort() {
	raw, err := os.ReadFile(sub("window-port"))
	if err != nil {
		return
	}
	port := strings.TrimSpace(string(raw))
	if p, err := strconv.Atoi(port); err == nil && p > 0 && isMynaServer(port) {
		uiPort = port
	}
}
