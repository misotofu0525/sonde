package auth

import (
	"crypto/ed25519"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

const (
	SchemeEd25519 = "SondeEd25519"
	SchemeBearer  = "Bearer"
	MaxClockSkew  = 90 * time.Second
)

// Verifier authenticates requests using stateless Ed25519 signatures validated
// against OpenSSH authorized_keys files (zero extra auth RTT), plus optional
// bearer token fallback.
type Verifier struct {
	keyFiles  []string
	tokenFile string

	mu         sync.RWMutex
	modTimes   map[string]time.Time
	pubKeys    map[string]ed25519.PublicKey // base64url(raw32) -> pubkey
	token      string
	tokenMtime time.Time
	nowFunc    func() time.Time
}

func NewVerifier(keyFiles []string, tokenFile string) *Verifier {
	v := &Verifier{
		keyFiles:  keyFiles,
		tokenFile: tokenFile,
		modTimes:  make(map[string]time.Time),
		pubKeys:   make(map[string]ed25519.PublicKey),
		nowFunc:   time.Now,
	}
	v.reloadIfChanged()
	return v
}

// SigningMessage constructs the canonical message signed by Sonde iOS.
// Format: "SONDE-V1\n<unix_ts>\n<METHOD>\n<PATH>"
func SigningMessage(ts string, method string, path string) []byte {
	return []byte("SONDE-V1\n" + ts + "\n" + strings.ToUpper(method) + "\n" + path)
}

// SignHeader produces a valid Authorization header value for tests and clients.
func SignHeader(priv ed25519.PrivateKey, method string, path string, now time.Time) string {
	ts := strconv.FormatInt(now.Unix(), 10)
	pub := priv.Public().(ed25519.PublicKey)
	sig := ed25519.Sign(priv, SigningMessage(ts, method, path))
	pubEnc := base64.RawURLEncoding.EncodeToString(pub)
	sigEnc := base64.RawURLEncoding.EncodeToString(sig)
	return fmt.Sprintf("%s %s.%s.%s", SchemeEd25519, ts, pubEnc, sigEnc)
}

func (v *Verifier) KeyCount() int {
	v.reloadIfChanged()
	v.mu.RLock()
	defer v.mu.RUnlock()
	return len(v.pubKeys)
}

func (v *Verifier) VerifyRequest(r *http.Request) error {
	v.reloadIfChanged()

	header := strings.TrimSpace(r.Header.Get("Authorization"))
	if header == "" {
		if q := strings.TrimSpace(r.URL.Query().Get("auth")); q != "" {
			header = SchemeEd25519 + " " + q
		}
	}
	if header == "" {
		return errors.New("missing authorization header")
	}

	if strings.HasPrefix(header, SchemeEd25519+" ") {
		payload := strings.TrimSpace(strings.TrimPrefix(header, SchemeEd25519+" "))
		return v.verifyEd25519(payload, r.Method, r.URL.Path)
	}
	if strings.HasPrefix(header, SchemeBearer+" ") {
		tok := strings.TrimSpace(strings.TrimPrefix(header, SchemeBearer+" "))
		return v.verifyToken(tok)
	}
	return errors.New("unsupported authorization scheme")
}

func (v *Verifier) verifyEd25519(payload string, method string, path string) error {
	parts := strings.Split(payload, ".")
	if len(parts) != 3 {
		return errors.New("malformed ed25519 auth token")
	}
	tsStr, pubStr, sigStr := parts[0], parts[1], parts[2]
	tsUnix, err := strconv.ParseInt(tsStr, 10, 64)
	if err != nil {
		return errors.New("invalid timestamp")
	}

	now := v.nowFunc()
	diff := now.Sub(time.Unix(tsUnix, 0))
	if diff < 0 {
		diff = -diff
	}
	if diff > MaxClockSkew {
		return fmt.Errorf("timestamp outside allowed window (%v)", diff.Round(time.Second))
	}

	v.mu.RLock()
	pub, ok := v.pubKeys[pubStr]
	v.mu.RUnlock()
	if !ok {
		return errors.New("unauthorized ed25519 public key")
	}

	sig, err := base64.RawURLEncoding.DecodeString(sigStr)
	if err != nil || len(sig) != ed25519.SignatureSize {
		return errors.New("malformed ed25519 signature")
	}

	msg := SigningMessage(tsStr, method, path)
	if !ed25519.Verify(pub, msg, sig) {
		return errors.New("ed25519 signature verification failed")
	}
	return nil
}

func (v *Verifier) verifyToken(tok string) error {
	v.mu.RLock()
	expected := v.token
	v.mu.RUnlock()
	if expected == "" || tok == "" {
		return errors.New("bearer token authentication disabled")
	}
	if subtle.ConstantTimeCompare([]byte(tok), []byte(expected)) != 1 {
		return errors.New("invalid bearer token")
	}
	return nil
}

func (v *Verifier) reloadIfChanged() {
	changed := false
	for _, f := range v.keyFiles {
		info, err := os.Stat(f)
		v.mu.RLock()
		prev, existed := v.modTimes[f]
		v.mu.RUnlock()
		if err != nil {
			if existed {
				changed = true
			}
			continue
		}
		if !existed || !info.ModTime().Equal(prev) {
			changed = true
			break
		}
	}

	tokenChanged := false
	if v.tokenFile != "" {
		info, err := os.Stat(v.tokenFile)
		v.mu.RLock()
		prev := v.tokenMtime
		v.mu.RUnlock()
		if err == nil && !info.ModTime().Equal(prev) {
			tokenChanged = true
		} else if err != nil && !prev.IsZero() {
			tokenChanged = true
		}
	}

	if !changed && !tokenChanged {
		return
	}

	v.mu.Lock()
	defer v.mu.Unlock()

	if changed {
		newKeys := make(map[string]ed25519.PublicKey)
		newMods := make(map[string]time.Time)
		for _, f := range v.keyFiles {
			info, err := os.Stat(f)
			if err != nil {
				continue
			}
			newMods[f] = info.ModTime()
			data, err := os.ReadFile(f)
			if err != nil {
				continue
			}
			for _, pk := range ParseAuthorizedEd25519Keys(data) {
				enc := base64.RawURLEncoding.EncodeToString(pk)
				newKeys[enc] = pk
			}
		}
		v.pubKeys = newKeys
		v.modTimes = newMods
	}

	if tokenChanged {
		if info, err := os.Stat(v.tokenFile); err == nil {
			if data, err := os.ReadFile(v.tokenFile); err == nil {
				v.token = strings.TrimSpace(string(data))
				v.tokenMtime = info.ModTime()
			}
		} else {
			v.token = ""
			v.tokenMtime = time.Time{}
		}
	}
}

// ParseAuthorizedEd25519Keys extracts raw 32-byte Ed25519 public keys from an
// OpenSSH authorized_keys file, ignoring comments, blank lines, and non-ed25519 entries.
func ParseAuthorizedEd25519Keys(data []byte) []ed25519.PublicKey {
	var out []ed25519.PublicKey
	rest := data
	for len(rest) > 0 {
		pub, _, _, next, err := ssh.ParseAuthorizedKey(rest)
		if err != nil {
			// Skip malformed or comment line and advance to next newline.
			idx := strings.IndexByte(string(rest), '\n')
			if idx < 0 {
				break
			}
			rest = rest[idx+1:]
			continue
		}
		rest = next
		if pub.Type() != ssh.KeyAlgoED25519 {
			continue
		}
		if cryptoPub, ok := pub.(ssh.CryptoPublicKey); ok {
			if edPub, ok := cryptoPub.CryptoPublicKey().(ed25519.PublicKey); ok && len(edPub) == ed25519.PublicKeySize {
				out = append(out, edPub)
			}
		}
	}
	return out
}
