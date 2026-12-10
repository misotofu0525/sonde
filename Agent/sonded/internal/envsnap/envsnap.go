package envsnap

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Snapshot holds a resolved process environment suitable for spawning CLI
// providers even when sonded runs under macOS LaunchAgent / Linux systemd
// without an interactive shell's PATH or proxy variables.
type Snapshot struct {
	mu   sync.RWMutex
	vars map[string]string
}

// Load builds an environment snapshot merging:
//  1. Current process environment
//  2. Login shell environment (`$SHELL -lc 'env -0'`, bounded by timeout)
//  3. Common CLI binary directories (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`)
//  4. Optional user overrides from `~/.config/sonde/env.json` (JSON object of string -> string)
func Load(ctx context.Context) *Snapshot {
	vars := parseEnviron(os.Environ())

	if shellVars := probeLoginShell(ctx); len(shellVars) > 0 {
		for k, v := range shellVars {
			if k == "PATH" {
				vars["PATH"] = mergePath(v, vars["PATH"])
			} else if _, exists := vars[k]; !exists || isUsefulShellVar(k) {
				vars[k] = v
			}
		}
	}

	home, _ := os.UserHomeDir()
	extraPaths := []string{
		filepath.Join(home, ".local", "bin"),
		"/opt/homebrew/bin",
		"/opt/homebrew/sbin",
		"/usr/local/bin",
		filepath.Join(home, "go", "bin"),
		filepath.Join(home, ".cargo", "bin"),
	}
	vars["PATH"] = mergePath(vars["PATH"], strings.Join(extraPaths, string(os.PathListSeparator)))

	if home != "" {
		overridePath := filepath.Join(home, ".config", "sonde", "env.json")
		if overrides := loadOverrides(overridePath); len(overrides) > 0 {
			for k, v := range overrides {
				if k == "PATH" {
					vars["PATH"] = mergePath(v, vars["PATH"])
				} else {
					vars[k] = v
				}
			}
		}
	}

	return &Snapshot{vars: vars}
}

// FromMap creates a deterministic snapshot for tests.
func FromMap(m map[string]string) *Snapshot {
	cp := make(map[string]string, len(m))
	for k, v := range m {
		cp[k] = v
	}
	return &Snapshot{vars: cp}
}

func (s *Snapshot) Get(key string) string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.vars[key]
}

func (s *Snapshot) Environ() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]string, 0, len(s.vars))
	for k, v := range s.vars {
		out = append(out, k+"="+v)
	}
	return out
}

// LookPath resolves binary name against the snapshot's PATH.
func (s *Snapshot) LookPath(name string) (string, error) {
	if strings.ContainsRune(name, os.PathSeparator) {
		info, err := os.Stat(name)
		if err != nil {
			return "", err
		}
		if !info.IsDir() && info.Mode()&0o111 != 0 {
			return name, nil
		}
		return "", os.ErrNotExist
	}

	pathVal := s.Get("PATH")
	for _, dir := range filepath.SplitList(pathVal) {
		if dir == "" {
			continue
		}
		cand := filepath.Join(dir, name)
		info, err := os.Stat(cand)
		if err == nil && !info.IsDir() && info.Mode()&0o111 != 0 {
			return cand, nil
		}
	}
	return exec.LookPath(name)
}

func isUsefulShellVar(k string) bool {
	upper := strings.ToUpper(k)
	switch upper {
	case "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
		"LANG", "LC_ALL", "LC_CTYPE", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
		"HOME", "USER", "SHELL":
		return true
	}
	return strings.HasSuffix(upper, "_PROXY") ||
		strings.HasPrefix(upper, "ANTHROPIC_") ||
		strings.HasPrefix(upper, "OPENAI_") ||
		strings.HasPrefix(upper, "GEMINI_") ||
		strings.HasPrefix(upper, "GOOGLE_") ||
		strings.HasPrefix(upper, "CLAUDE_") ||
		strings.HasPrefix(upper, "CODEX_")
}

func probeLoginShell(parent context.Context) map[string]string {
	shell := os.Getenv("SHELL")
	if shell == "" {
		if _, err := os.Stat("/bin/zsh"); err == nil {
			shell = "/bin/zsh"
		} else {
			shell = "/bin/bash"
		}
	}
	ctx, cancel := context.WithTimeout(parent, 2500*time.Millisecond)
	defer cancel()

	cmd := exec.CommandContext(ctx, shell, "-lc", "env -0")
	cmd.Stdin = nil
	out, err := cmd.Output()
	if err != nil || len(out) == 0 {
		return nil
	}
	return parseNullEnv(out)
}

func parseNullEnv(raw []byte) map[string]string {
	res := make(map[string]string)
	for _, entry := range bytes.Split(raw, []byte{0}) {
		if len(entry) == 0 {
			continue
		}
		idx := bytes.IndexByte(entry, '=')
		if idx <= 0 {
			continue
		}
		k := string(entry[:idx])
		v := string(entry[idx+1:])
		res[k] = v
	}
	return res
}

func parseEnviron(env []string) map[string]string {
	res := make(map[string]string, len(env))
	for _, item := range env {
		idx := strings.IndexByte(item, '=')
		if idx <= 0 {
			continue
		}
		res[item[:idx]] = item[idx+1:]
	}
	return res
}

func mergePath(primary, secondary string) string {
	seen := make(map[string]struct{})
	var parts []string
	for _, raw := range []string{primary, secondary} {
		for _, p := range filepath.SplitList(raw) {
			p = strings.TrimSpace(p)
			if p == "" {
				continue
			}
			if _, ok := seen[p]; ok {
				continue
			}
			seen[p] = struct{}{}
			parts = append(parts, p)
		}
	}
	return strings.Join(parts, string(os.PathListSeparator))
}

func loadOverrides(path string) map[string]string {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var out map[string]string
	if err := json.Unmarshal(data, &out); err != nil {
		return nil
	}
	return out
}
