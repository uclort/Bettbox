package toolbox

import (
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/iface"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// BETTBOX-CUSTOM: 为网络面板流量统计识别每条连接的真实出站网络接口及分类。
const (
	TrafficInterfaceWifiEthernet = "wifi_ethernet"
	TrafficInterfaceCellular     = "cellular"
	TrafficInterfaceVPN          = "vpn"
	TrafficInterfaceLoopback     = "loopback"
	TrafficInterfaceOther        = "other"

	defaultIfaceCacheTTL = 5 * time.Second
)

type cachedDefaultIface struct {
	name string
	at   time.Time
}

var (
	trafficTailscalePrefix  = netip.MustParsePrefix("100.64.0.0/10")
	resolveInterfaceByAddr  = defaultResolveInterfaceByAddr
	resolveDefaultInterface = defaultResolveDefaultInterface
	defaultIfaceCacheMu     sync.Mutex
	defaultIfaceV4Cache     cachedDefaultIface
	defaultIfaceV6Cache     cachedDefaultIface
)

func defaultResolveInterfaceByAddr(addr netip.Addr) string {
	resolved, err := iface.ResolveInterfaceByAddr(addr)
	if err != nil || resolved == nil {
		return ""
	}
	return strings.TrimSpace(resolved.Name)
}

func defaultResolveDefaultInterface(dst netip.Addr) string {
	if name := strings.TrimSpace(dialer.DefaultInterface.Load()); name != "" {
		return name
	}
	if finder := dialer.DefaultInterfaceFinder.Load(); finder != nil {
		if name := strings.TrimSpace(finder.FindInterfaceName(dst)); name != "" {
			return name
		}
	}
	isV6 := dst.IsValid() && dst.Is6()
	now := trafficNow()
	defaultIfaceCacheMu.Lock()
	entry := defaultIfaceV4Cache
	if isV6 {
		entry = defaultIfaceV6Cache
	}
	if !entry.at.IsZero() && now.Sub(entry.at) < defaultIfaceCacheTTL {
		defaultIfaceCacheMu.Unlock()
		return entry.name
	}
	defaultIfaceCacheMu.Unlock()

	name := strings.TrimSpace(dialer.ResolveInterfaceName("", dst))
	defaultIfaceCacheMu.Lock()
	if isV6 {
		defaultIfaceV6Cache = cachedDefaultIface{name: name, at: now}
	} else {
		defaultIfaceV4Cache = cachedDefaultIface{name: name, at: now}
	}
	defaultIfaceCacheMu.Unlock()
	return name
}

func resolveTrafficInterface(info *statistic.TrackerInfo) (group string, raw string) {
	if info == nil {
		return "", ""
	}
	if isRejectedTrafficChain(info.Chain) && strings.TrimSpace(info.OutboundLocalAddress) == "" {
		return "", ""
	}

	if localIP, ok := parseTrafficSocketIP(info.OutboundLocalAddress); ok {
		if localIP.IsLoopback() {
			return TrafficInterfaceLoopback, "lo"
		}
		if name := resolveInterfaceByAddr(localIP); name != "" {
			return classifyTrafficInterface(name)
		}
		if trafficTailscalePrefix.Contains(localIP) {
			return TrafficInterfaceVPN, "tailscale"
		}
	}

	var dstIP netip.Addr
	if remoteIP, ok := parseTrafficSocketIP(info.OutboundRemoteAddress); ok {
		dstIP = remoteIP
	} else if info.Metadata != nil && info.Metadata.DstIP.IsValid() {
		dstIP = info.Metadata.DstIP.Unmap()
	}

	if dstIP.IsValid() && dstIP.IsLoopback() {
		return TrafficInterfaceLoopback, "lo"
	}

	if len(info.Chain) > 0 {
		nodeLower := strings.ToLower(strings.TrimSpace(info.Chain[0]))
		if strings.Contains(nodeLower, "tailscale") || strings.Contains(nodeLower, "wireguard") {
			return TrafficInterfaceVPN, strings.TrimSpace(info.Chain[0])
		}
	}

	if name := resolveDefaultInterface(dstIP); name != "" {
		return classifyTrafficInterface(name)
	}

	if dstIP.IsValid() && trafficTailscalePrefix.Contains(dstIP) {
		return TrafficInterfaceVPN, "tailscale"
	}

	return TrafficInterfaceOther, ""
}

func isRejectedTrafficChain(chain []string) bool {
	for _, item := range chain {
		upper := strings.ToUpper(strings.TrimSpace(item))
		if upper == "REJECT" || upper == "REJECT-DROP" || upper == "REJECT-NO-DROP" {
			return true
		}
	}
	return false
}

func parseTrafficSocketIP(raw string) (netip.Addr, bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return netip.Addr{}, false
	}
	if addrPort, err := netip.ParseAddrPort(raw); err == nil {
		ip := addrPort.Addr().Unmap()
		if !ip.IsValid() || ip.IsUnspecified() {
			return netip.Addr{}, false
		}
		return ip, true
	}
	if ip, err := netip.ParseAddr(strings.Trim(raw, "[]")); err == nil {
		ip = ip.Unmap()
		if !ip.IsValid() || ip.IsUnspecified() {
			return netip.Addr{}, false
		}
		return ip, true
	}
	return netip.Addr{}, false
}

func classifyTrafficInterface(rawName string) (group string, sub string) {
	trimmed := strings.TrimSpace(rawName)
	if trimmed == "" {
		return TrafficInterfaceOther, ""
	}
	lower := strings.ToLower(trimmed)

	switch {
	case lower == "lo" || lower == "lo0" || strings.HasPrefix(lower, "loopback"):
		return TrafficInterfaceLoopback, trimmed
	case isCellularInterfaceName(lower):
		return TrafficInterfaceCellular, trimmed
	case isVPNInterfaceName(lower):
		return TrafficInterfaceVPN, trimmed
	case isWifiOrEthernetInterfaceName(lower):
		return TrafficInterfaceWifiEthernet, trimmed
	default:
		return TrafficInterfaceOther, trimmed
	}
}

func isCellularInterfaceName(lower string) bool {
	prefixes := []string{
		"pdp_ip",
		"rmnet",
		"v4-rmnet",
		"ccmni",
		"seth_lte",
		"clat",
		"wwan",
		"wwp",
		"cell",
		"mobile",
	}
	for _, prefix := range prefixes {
		if strings.HasPrefix(lower, prefix) {
			return true
		}
	}
	return strings.Contains(lower, "cellular") ||
		strings.Contains(lower, "蜂窝") ||
		strings.Contains(lower, "移动网络")
}

func isVPNInterfaceName(lower string) bool {
	prefixes := []string{
		"utun",
		"tun",
		"tap",
		"wg",
		"tailscale",
		"zt",
		"ipsec",
		"ppp",
		"gif",
		"stf",
		"feth",
	}
	for _, prefix := range prefixes {
		if strings.HasPrefix(lower, prefix) {
			return true
		}
	}
	return strings.Contains(lower, "vpn") ||
		strings.Contains(lower, "wireguard") ||
		strings.Contains(lower, "tailscale") ||
		strings.Contains(lower, "zerotier") ||
		strings.Contains(lower, "wintun")
}

func isWifiOrEthernetInterfaceName(lower string) bool {
	if len(lower) >= 3 && strings.HasPrefix(lower, "en") && lower[2] >= '0' && lower[2] <= '9' {
		return true
	}
	prefixes := []string{
		"eth",
		"wlan",
		"wlp",
		"wlx",
		"wifi",
		"wi-fi",
		"eno",
		"ens",
		"enp",
		"enx",
		"em",
		"bridge",
		"bond",
		"usb",
		"rndis",
		"ncm",
	}
	for _, prefix := range prefixes {
		if strings.HasPrefix(lower, prefix) {
			return true
		}
	}
	return strings.Contains(lower, "wi-fi") ||
		strings.Contains(lower, "wifi") ||
		strings.Contains(lower, "wlan") ||
		strings.Contains(lower, "wireless") ||
		strings.Contains(lower, "ethernet") ||
		strings.Contains(lower, "以太网") ||
		strings.Contains(lower, "无线") ||
		strings.Contains(lower, "本地连接") ||
		strings.Contains(lower, "lan")
}
