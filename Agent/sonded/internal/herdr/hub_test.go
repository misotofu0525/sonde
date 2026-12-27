package herdr

import (
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

func TestComputePaneUpdateUTF8SafeDelta(t *testing.T) {
	prefix := strings.Repeat("中文日志输出 line ok\n", 40)
	prev := prefix + "正在编译中…"
	next := prefix + "正在编译中… 完成 (12ms)\n"

	upd := ComputePaneUpdate("w1:p1", "sum2", "sum1", 320, 42, prev, next)
	if upd.Mode != "delta" {
		t.Fatalf("expected delta mode, got %s", upd.Mode)
	}
	if upd.BaseChecksum != "sum1" || upd.Checksum != "sum2" {
		t.Fatalf("unexpected checksums: base=%s sum=%s", upd.BaseChecksum, upd.Checksum)
	}
	if !utf8.ValidString(upd.AppendText) {
		t.Fatal("append text is not valid UTF-8")
	}
	reconstructed := prev[:upd.PrefixBytes] + upd.AppendText
	if reconstructed != next {
		t.Fatalf("reconstructed mismatch: got %q want %q", reconstructed, next)
	}
}

func TestComputePaneUpdateMidRuneDivergence(t *testing.T) {
	prefix := strings.Repeat("日志 prefix ok\n", 40)
	// "中" (E4 B8 AD) vs "串" (E4 B8 B2) share first 2 bytes!
	prev := prefix + "中"
	next := prefix + "串"
	upd := ComputePaneUpdate("w1:p1", "sum2", "sum1", 320, 43, prev, next)
	if upd.Mode != "delta" {
		t.Fatalf("expected delta mode, got %s", upd.Mode)
	}
	if !utf8.ValidString(prev[:upd.PrefixBytes]) || !utf8.ValidString(upd.AppendText) {
		t.Fatal("split broke a UTF-8 rune boundary")
	}
	if prev[:upd.PrefixBytes]+upd.AppendText != next {
		t.Fatalf("reconstructed mismatch")
	}
}

func TestComputePaneUpdateFallsBackToFullOnMajorRewrite(t *testing.T) {
	prev := strings.Repeat("old content\n", 40)
	next := strings.Repeat("brand new content\n", 40)
	upd := ComputePaneUpdate("w1:p1", "sum2", "sum1", 320, 2, prev, next)
	if upd.Mode != "full" || upd.Text != next {
		t.Fatalf("expected full mode fallback, got mode=%s len=%d", upd.Mode, len(upd.Text))
	}
}

func TestChecksumIgnoresSnow(t *testing.T) {
	screen := func(sky, prompt string) string {
		return "  ⠈ Claude Code v2.1.358 " + sky + "\n   " + sky + "\n  /snow to turn off\n❯ " + prompt + "\n"
	}
	sum := func(text string) string { return Checksum(withoutSnow(text)) }
	if sum(screen("⠂  *", "")) != sum(screen("✻ ⠐", "")) {
		t.Fatal("falling snow must not change the checksum")
	}
	if sum(screen("⠂", "")) == sum(screen("⠂", "hello")) {
		t.Fatal("typing below the snow must change the checksum")
	}
	if withoutSnow("⏺ a *b*\n") != "⏺ a *b*\n" {
		t.Fatal("screens without the snow hint must stay untouched")
	}
}

func TestVisibleOnlyReadIsBackfilledOnceTheScreenSettles(t *testing.T) {
	now := time.Now()
	w := &paneWatcher{isShallow: true, lastChangeAt: now.Add(-100 * time.Millisecond)}
	if w.needsBackfill(now) {
		t.Fatal("must not read history while output is still streaming")
	}
	if !w.needsBackfill(now.Add(2 * time.Second)) {
		t.Fatal("a settled screen must get its history read")
	}
	w.isShallow = false
	if w.needsBackfill(now.Add(2 * time.Second)) {
		t.Fatal("a complete read must not be repeated")
	}
}
