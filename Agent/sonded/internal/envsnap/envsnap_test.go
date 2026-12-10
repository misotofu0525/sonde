package envsnap

import (
	"os"
	"path/filepath"
	"testing"
)

func TestParseNullEnvAndMergePath(t *testing.T) {
	raw := []byte("PATH=/custom/bin:/usr/bin\x00HTTPS_PROXY=http://127.0.0.1:7890\x00EMPTY=\x00INVALID\x00")
	m := parseNullEnv(raw)
	if m["PATH"] != "/custom/bin:/usr/bin" {
		t.Fatalf("unexpected PATH: %q", m["PATH"])
	}
	if m["HTTPS_PROXY"] != "http://127.0.0.1:7890" {
		t.Fatalf("unexpected HTTPS_PROXY: %q", m["HTTPS_PROXY"])
	}
	if _, ok := m["INVALID"]; ok {
		t.Fatalf("should ignore entries without '='")
	}

	merged := mergePath("/a:/b:/a", "/b:/c")
	if merged != "/a:/b:/c" {
		t.Fatalf("mergePath = %q, want /a:/b:/c", merged)
	}
}

func TestLookPathFromSnapshot(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "fake-cli")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	snap := FromMap(map[string]string{"PATH": dir})
	found, err := snap.LookPath("fake-cli")
	if err != nil {
		t.Fatalf("LookPath failed: %v", err)
	}
	if found != bin {
		t.Fatalf("LookPath = %q, want %q", found, bin)
	}
}
