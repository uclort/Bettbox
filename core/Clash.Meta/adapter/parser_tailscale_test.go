//go:build with_gvisor && !no_tailscale

package adapter

import (
	"testing"

	"github.com/metacubex/mihomo/adapter/outbound"
)

// BETTBOX-CUSTOM: 上游 v1.20.3 起 ParseProxy 给 tailscale 套 overlayAdapter，
// 内置节点的状态、登录、预热和 DNS 监视都依赖 AsTailscaleNode 穿过这层包装取到节点。
func TestAsTailscaleNodeUnwrapsParsedProxy(t *testing.T) {
	proxy, err := ParseProxy(map[string]any{
		"name":      "Bettbox-Tailscale",
		"type":      "tailscale",
		"state-dir": "tailscale-parse-test/a",
	})
	if err != nil {
		t.Fatalf("ParseProxy: %v", err)
	}
	t.Cleanup(func() { _ = proxy.Close() })

	if _, ok := outbound.AsTailscaleNode(proxy.Adapter()); !ok {
		t.Fatalf("AsTailscaleNode should unwrap %T", proxy.Adapter())
	}
	if _, ok := outbound.GetOverlayStatus(t.Context(), proxy.Adapter()); !ok {
		t.Fatal("parsed tailscale proxy should still be an overlay")
	}
}
