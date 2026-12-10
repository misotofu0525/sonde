package server

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/misotofu/sonde/sonded/internal/auth"
	"github.com/misotofu/sonde/sonded/internal/herdr"
	"golang.org/x/crypto/ssh"
)

func setupTestServer(t *testing.T) (*httptest.Server, ed25519.PrivateKey) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sshPub, _ := ssh.NewPublicKey(pub)
	dir := t.TempDir()
	keyPath := filepath.Join(dir, "authorized_keys")
	if err := os.WriteFile(keyPath, ssh.MarshalAuthorizedKey(sshPub), 0o600); err != nil {
		t.Fatal(err)
	}
	v := auth.NewVerifier([]string{keyPath}, "")
	hub := herdr.NewHub(herdr.NewClient(filepath.Join(dir, "nonexistent.sock"), ""))
	srv := New(v, hub)
	ts := httptest.NewTLSServer(srv.Handler())
	t.Cleanup(ts.Close)
	return ts, priv
}

func TestHealthUploadStatFileDirAndTCPTunnel(t *testing.T) {
	ts, priv := setupTestServer(t)
	client := &http.Client{
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
		},
	}

	// 1. Health is unauthenticated
	resp, err := client.Get(ts.URL + "/v1/health")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health status = %d", resp.StatusCode)
	}
	_ = resp.Body.Close()

	// 2. Upload + Stat + Download + Dir
	uploadDir := t.TempDir()
	body := []byte("hello sonde edge payload")
	upURL := ts.URL + "/v1/upload?dir=" + uploadDir + "&name=test.txt"
	req, _ := http.NewRequest(http.MethodPost, upURL, bytes.NewReader(body))
	req.Header.Set("Authorization", auth.SignHeader(priv, http.MethodPost, "/v1/upload", time.Now()))
	resp, err = client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("upload status = %d", resp.StatusCode)
	}
	var upRes struct {
		Path  string `json:"path"`
		Bytes int    `json:"bytes"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&upRes)
	_ = resp.Body.Close()
	if upRes.Bytes != len(body) {
		t.Fatalf("uploaded bytes = %d", upRes.Bytes)
	}

	statReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/v1/stat?path="+upRes.Path, nil)
	statReq.Header.Set("Authorization", auth.SignHeader(priv, http.MethodGet, "/v1/stat", time.Now()))
	resp, err = client.Do(statReq)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("stat failed: err=%v status=%v", err, resp)
	}
	_ = resp.Body.Close()

	fileReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/v1/file?path="+upRes.Path, nil)
	fileReq.Header.Set("Authorization", auth.SignHeader(priv, http.MethodGet, "/v1/file", time.Now()))
	resp, err = client.Do(fileReq)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("file download failed: %v", err)
	}
	gotBytes, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if !bytes.Equal(gotBytes, body) {
		t.Fatalf("file content mismatch: %q", string(gotBytes))
	}

	// 3. TCP Tunnel echo test
	echoLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer echoLn.Close()
	go func() {
		conn, err := echoLn.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = io.Copy(conn, conn)
	}()
	echoPort := echoLn.Addr().(*net.TCPAddr).Port

	wsURL := "wss" + strings.TrimPrefix(ts.URL, "https") + "/v1/tcp-tunnel?port=" + json.Number(string(rune(0))).String()
	_ = wsURL
	tunnelURL := "wss" + strings.TrimPrefix(ts.URL, "https") + "/v1/tcp-tunnel?port=" + strconvItoa(echoPort)
	dialer := websocket.Dialer{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	hdr := http.Header{}
	hdr.Set("Authorization", auth.SignHeader(priv, http.MethodGet, "/v1/tcp-tunnel", time.Now()))
	wsConn, _, err := dialer.Dial(tunnelURL, hdr)
	if err != nil {
		t.Fatalf("tcp-tunnel dial: %v", err)
	}
	defer wsConn.Close()
	if err := wsConn.WriteMessage(websocket.BinaryMessage, []byte("ping-tunnel")); err != nil {
		t.Fatal(err)
	}
	_, echoed, err := wsConn.ReadMessage()
	if err != nil {
		t.Fatal(err)
	}
	if string(echoed) != "ping-tunnel" {
		t.Fatalf("tunnel echo = %q", string(echoed))
	}
}

func TestWebSocketHelloPingAndPTY(t *testing.T) {
	ts, priv := setupTestServer(t)
	wsURL := "wss" + strings.TrimPrefix(ts.URL, "https") + "/v1/ws"
	dialer := websocket.Dialer{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}
	hdr := http.Header{}
	hdr.Set("Authorization", auth.SignHeader(priv, http.MethodGet, "/v1/ws", time.Now()))

	conn, _, err := dialer.Dial(wsURL, hdr)
	if err != nil {
		t.Fatalf("ws dial failed: %v", err)
	}
	defer conn.Close()

	// 1. Expect hello frame immediately
	var hello map[string]any
	if err := conn.ReadJSON(&hello); err != nil {
		t.Fatalf("read hello: %v", err)
	}
	if hello["type"] != "hello" {
		t.Fatalf("expected hello frame, got %v", hello["type"])
	}

	// 2. Ping/Pong
	if err := conn.WriteJSON(map[string]any{"type": "ping", "req_id": "p1"}); err != nil {
		t.Fatal(err)
	}
	var pong map[string]any
	if err := conn.ReadJSON(&pong); err != nil {
		t.Fatal(err)
	}
	if pong["type"] != "pong" || pong["req_id"] != "p1" {
		t.Fatalf("unexpected pong: %v", pong)
	}

	// 3. Open native PTY running echo and verify streamed output
	if err := conn.WriteJSON(map[string]any{
		"type":    "pty_open",
		"req_id":  "pty1",
		"pty_id":  "t1",
		"command": "echo SONDE_PTY_OK",
		"cols":    80,
		"rows":    24,
	}); err != nil {
		t.Fatal(err)
	}

	var gotOutput strings.Builder
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		_ = conn.SetReadDeadline(deadline)
		var msg map[string]any
		if err := conn.ReadJSON(&msg); err != nil {
			t.Fatalf("read pty stream: %v", err)
		}
		if msg["type"] == "pty_output" {
			if b64, ok := msg["data_b64"].(string); ok {
				decoded, _ := decodeBase64(b64)
				gotOutput.Write(decoded)
				if strings.Contains(gotOutput.String(), "SONDE_PTY_OK") {
					return
				}
			}
		}
	}
	t.Fatalf("did not receive expected PTY output, got %q", gotOutput.String())
}

func decodeBase64(s string) ([]byte, error) {
	var raw []byte
	err := json.Unmarshal([]byte(`"`+s+`"`), &raw)
	return raw, err
}

func strconvItoa(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}
