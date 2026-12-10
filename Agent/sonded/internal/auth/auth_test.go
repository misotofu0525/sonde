package auth

import (
	"crypto/ed25519"
	"crypto/rand"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

func TestEd25519AuthorizedKeysAndSignatureVerification(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sshPub, err := ssh.NewPublicKey(pub)
	if err != nil {
		t.Fatal(err)
	}
	// Include realistic OpenSSH options prefix like `from="100.64.0.42"`
	authLine := "from=\"100.64.0.42\",no-agent-forwarding " + string(ssh.MarshalAuthorizedKey(sshPub))

	dir := t.TempDir()
	keyPath := filepath.Join(dir, "authorized_keys")
	if err := os.WriteFile(keyPath, []byte("# comment\n\n"+authLine), 0o600); err != nil {
		t.Fatal(err)
	}

	v := NewVerifier([]string{keyPath}, "")
	if got := v.KeyCount(); got != 1 {
		t.Fatalf("expected 1 authorized key, got %d", got)
	}

	now := time.Unix(1760000000, 0)
	v.nowFunc = func() time.Time { return now }

	// 1. Valid request succeeds
	req, _ := http.NewRequest(http.MethodGet, "https://127.0.0.1:7420/v1/ws", nil)
	req.Header.Set("Authorization", SignHeader(priv, http.MethodGet, "/v1/ws", now))
	if err := v.VerifyRequest(req); err != nil {
		t.Fatalf("expected valid auth, got error: %v", err)
	}

	// 2. Tampered path fails
	reqBadPath, _ := http.NewRequest(http.MethodGet, "https://127.0.0.1:7420/v1/file", nil)
	reqBadPath.Header.Set("Authorization", SignHeader(priv, http.MethodGet, "/v1/ws", now))
	if err := v.VerifyRequest(reqBadPath); err == nil {
		t.Fatal("expected tampered path to fail verification")
	}

	// 3. Stale timestamp fails
	reqStale, _ := http.NewRequest(http.MethodGet, "https://127.0.0.1:7420/v1/ws", nil)
	reqStale.Header.Set("Authorization", SignHeader(priv, http.MethodGet, "/v1/ws", now.Add(-120*time.Second)))
	if err := v.VerifyRequest(reqStale); err == nil {
		t.Fatal("expected expired timestamp to fail verification")
	}

	// 4. Unknown key fails
	_, otherPriv, _ := ed25519.GenerateKey(rand.Reader)
	reqUnknown, _ := http.NewRequest(http.MethodGet, "https://127.0.0.1:7420/v1/ws", nil)
	reqUnknown.Header.Set("Authorization", SignHeader(otherPriv, http.MethodGet, "/v1/ws", now))
	if err := v.VerifyRequest(reqUnknown); err == nil {
		t.Fatal("expected unauthorized key to fail verification")
	}
}
