package tlscert

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"time"
)

type Bundle struct {
	TLSConfig   *tls.Config
	Fingerprint string // "SHA256:<base64-no-pad>" of leaf DER certificate
	CertPath    string
	KeyPath     string
}

// LoadOrGenerate loads an existing self-signed TLS cert from dir, or generates
// a 10-year ECDSA P-256 cert containing localhost + all local LAN/Tailscale IPs.
func LoadOrGenerate(dir string) (*Bundle, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("create cert dir: %w", err)
	}
	certPath := filepath.Join(dir, "tls.crt")
	keyPath := filepath.Join(dir, "tls.key")

	var cert tls.Certificate
	var err error
	if _, statErr := os.Stat(certPath); statErr == nil {
		cert, err = tls.LoadX509KeyPair(certPath, keyPath)
		if err == nil && len(cert.Certificate) > 0 {
			return makeBundle(cert, certPath, keyPath), nil
		}
	}

	cert, err = generateAndSave(certPath, keyPath)
	if err != nil {
		return nil, err
	}
	return makeBundle(cert, certPath, keyPath), nil
}

func makeBundle(cert tls.Certificate, certPath string, keyPath string) *Bundle {
	sum := sha256.Sum256(cert.Certificate[0])
	fp := "SHA256:" + base64.RawStdEncoding.EncodeToString(sum[:])

	cfg := &tls.Config{
		Certificates:           []tls.Certificate{cert},
		MinVersion:             tls.VersionTLS13,
		NextProtos:             []string{"h2", "http/1.1"},
		SessionTicketsDisabled: false,
	}
	return &Bundle{
		TLSConfig:   cfg,
		Fingerprint: fp,
		CertPath:    certPath,
		KeyPath:     keyPath,
	}
}

func generateAndSave(certPath string, keyPath string) (tls.Certificate, error) {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("generate key: %w", err)
	}

	serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
	serial, err := rand.Int(rand.Reader, serialLimit)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("generate serial: %w", err)
	}

	host, _ := os.Hostname()
	if host == "" {
		host = "sonde-host"
	}

	ips := []net.IP{net.ParseIP("127.0.0.1"), net.ParseIP("::1")}
	seenIP := map[string]bool{"127.0.0.1": true, "::1": true}
	if ifaces, err := net.InterfaceAddrs(); err == nil {
		for _, addr := range ifaces {
			if ipNet, ok := addr.(*net.IPNet); ok && ipNet.IP != nil {
				s := ipNet.IP.String()
				if !seenIP[s] {
					seenIP[s] = true
					ips = append(ips, ipNet.IP)
				}
			}
		}
	}

	now := time.Now()
	tmpl := &x509.Certificate{
		SerialNumber: serial,
		Subject: pkix.Name{
			CommonName:   "sonded-" + host,
			Organization: []string{"Sonde Edge Agent"},
		},
		NotBefore:             now.Add(-1 * time.Hour),
		NotAfter:              now.Add(10 * 365 * 24 * time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              []string{"localhost", host},
		IPAddresses:           ips,
	}

	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("create certificate: %w", err)
	}

	keyDER, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("marshal key: %w", err)
	}

	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER})

	if err := os.WriteFile(certPath, certPEM, 0o644); err != nil {
		return tls.Certificate{}, fmt.Errorf("write cert: %w", err)
	}
	if err := os.WriteFile(keyPath, keyPEM, 0o600); err != nil {
		return tls.Certificate{}, fmt.Errorf("write key: %w", err)
	}

	return tls.X509KeyPair(certPEM, keyPEM)
}
