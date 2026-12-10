package main

import (
	"context"
	"crypto/tls"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/misotofu/sonde/sonded/internal/auth"
	"github.com/misotofu/sonde/sonded/internal/envsnap"
	"github.com/misotofu/sonde/sonded/internal/herdr"
	"github.com/misotofu/sonde/sonded/internal/provider/agy"
	"github.com/misotofu/sonde/sonded/internal/server"
	"github.com/misotofu/sonde/sonded/internal/session"
	"github.com/misotofu/sonde/sonded/internal/tlscert"
)

func main() {
	home, _ := os.UserHomeDir()
	defaultCertDir := filepath.Join(home, ".config", "sonde")
	defaultAuthKeys := filepath.Join(home, ".ssh", "authorized_keys") + "," + filepath.Join(home, ".config", "sonde", "authorized_keys")
	defaultTokenFile := filepath.Join(home, ".config", "sonde", "token")

	listenAddr := flag.String("listen", ":7420", "HTTPS/WSS listen address")
	certDir := flag.String("cert-dir", defaultCertDir, "Directory for auto-generated TLS cert/key")
	herdrSock := flag.String("herdr-sock", herdr.DefaultSocketPath(), "Path to herdr.sock")
	herdrBin := flag.String("herdr-bin", "", "Optional explicit path to herdr binary")
	agyBin := flag.String("agy-bin", "", "Optional explicit path to agy binary")
	authKeys := flag.String("authorized-keys", defaultAuthKeys, "Comma-separated OpenSSH authorized_keys files")
	tokenFile := flag.String("token-file", defaultTokenFile, "Optional bearer token file fallback")
	printFP := flag.Bool("print-fingerprint", false, "Print TLS certificate SHA256 fingerprint and exit")
	showVersion := flag.Bool("version", false, "Print version and exit")
	flag.Parse()

	if *showVersion {
		fmt.Printf("sonded %s (protocol %d)\n", server.Version, server.ProtocolVer)
		return
	}

	bundle, err := tlscert.LoadOrGenerate(*certDir)
	if err != nil {
		log.Fatalf("load/generate tls cert: %v", err)
	}

	if *printFP {
		fmt.Println(bundle.Fingerprint)
		return
	}

	var keyFiles []string
	for _, p := range strings.Split(*authKeys, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			keyFiles = append(keyFiles, p)
		}
	}
	verifier := auth.NewVerifier(keyFiles, *tokenFile)
	herdrClient := herdr.NewClient(*herdrSock, *herdrBin)
	hub := herdr.NewHub(herdrClient)

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	env := envsnap.Load(ctx)
	sessionMgr := session.NewManager()
	sessionMgr.Register(agy.NewACPAdapter(env, *agyBin))
	defer sessionMgr.Shutdown()

	hub.Run(ctx)
	srv := server.New(verifier, hub).WithSessions(sessionMgr)

	httpServer := &http.Server{
		Addr:              *listenAddr,
		Handler:           srv.Handler(),
		TLSConfig:         bundle.TLSConfig,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	rawListener, err := net.Listen("tcp", *listenAddr)
	if err != nil {
		log.Fatalf("listen %s: %v", *listenAddr, err)
	}
	tlsListener := tls.NewListener(tcpKeepAliveListener{rawListener.(*net.TCPListener)}, bundle.TLSConfig)

	log.Printf("sonded %s (protocol %d) listening on https://%s", server.Version, server.ProtocolVer, *listenAddr)
	log.Printf("tls fingerprint: %s", bundle.Fingerprint)
	log.Printf("authorized ed25519 keys loaded: %d", verifier.KeyCount())
	log.Printf("herdr socket: %s (bin: %s)", herdrClient.SocketPath(), herdrClient.HerdrBin())
	for _, p := range sessionMgr.Providers(ctx) {
		log.Printf("provider %s: available=%v (%s)", p.ID, p.Available, p.Detail)
	}

	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = httpServer.Shutdown(shutdownCtx)
	}()

	if err := httpServer.Serve(tlsListener); err != nil && err != http.ErrServerClosed {
		log.Fatalf("serve: %v", err)
	}
}

type tcpKeepAliveListener struct {
	*net.TCPListener
}

func (ln tcpKeepAliveListener) Accept() (net.Conn, error) {
	tc, err := ln.AcceptTCP()
	if err != nil {
		return nil, err
	}
	_ = tc.SetKeepAlive(true)
	_ = tc.SetKeepAlivePeriod(20 * time.Second)
	_ = tc.SetNoDelay(true)
	return tc, nil
}
