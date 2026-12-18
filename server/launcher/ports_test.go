package main

import (
	"net"
	"net/http"
	"strconv"
	"testing"
)

func listenAny(t *testing.T) (net.Listener, string) {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(l.Addr().String())
	return l, port
}

func TestClaimWindowPortStepsAroundOtherPrograms(t *testing.T) {
	t.Setenv("MYNA_SERVER_HOME", t.TempDir())
	other, port := listenAny(t)
	defer other.Close()
	go func() {
		_ = http.Serve(other, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("something else")) }))
	}()
	uiPort = port
	l, running := claimWindowPort(false)
	if running || l == nil {
		t.Fatalf("another program was mistaken for Myna Server")
	}
	defer l.Close()
	if uiPort == port {
		t.Fatalf("kept the port another program holds")
	}
}

func TestClaimWindowPortFindsRunningServer(t *testing.T) {
	t.Setenv("MYNA_SERVER_HOME", t.TempDir())
	mine, port := listenAny(t)
	defer mine.Close()
	go func() {
		_ = http.Serve(mine, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == identityPath {
				_, _ = w.Write([]byte(identityAnswer))
			}
		}))
	}()
	uiPort = port
	l, running := claimWindowPort(false)
	if !running || l != nil {
		t.Fatalf("a running Myna Server was not recognised")
	}
}

func TestPortSettings(t *testing.T) {
	uiPort, lanPort = strconv.Itoa(defaultWindowPort), strconv.Itoa(defaultNetworkPort)
	applyPortSettings(launcherSettings{WindowPort: 8999, NetworkPort: 50123})
	if uiPort != strconv.Itoa(defaultWindowPort) || lanPort != "50123" {
		t.Fatalf("got window %s, network %s", uiPort, lanPort)
	}
}

func TestFreeLocalPort(t *testing.T) {
	port, err := freeLocalPort()
	if err != nil || port == "" || port == "0" {
		t.Fatalf("no free port: %q %v", port, err)
	}
}
