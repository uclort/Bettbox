//go:build darwin

package dhcp

import (
	"bufio"
	"context"
	"net"
	"net/netip"
	"os/exec"
	"strconv"
	"strings"
)

func resolveDNSFromSystem(ctx context.Context, ifaceName string) ([]netip.Addr, error) {
	iface, err := net.InterfaceByName(ifaceName)
	if err != nil {
		return nil, err
	}

	// BETTBOX-CUSTOM: 先读 DHCP 租约里的 DNS。Bettbox 开启 TUN 时会把默认出口网络服务的
	// DNS 手动改成 223.5.5.5，scutil 的 Scoped Resolver 随之变化；企业网络封锁公网 DNS 时，
	// 跟随接口 DNS 的直连代理会因此解析超时。DHCP 租约不受手动 DNS 影响。
	if output, err := exec.CommandContext(ctx, "/usr/sbin/ipconfig", "getpacket", ifaceName).Output(); err == nil {
		if servers := parseDHCPPacketDNS(string(output)); len(servers) > 0 {
			return servers, nil
		}
	}

	// 非 DHCP 接口（静态地址、PPP、VPN 等）没有租约，回退到系统 Scoped Resolver。
	output, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--dns").Output()
	if err != nil {
		return nil, err
	}

	servers := parseScopedDNS(string(output), iface.Index)
	if len(servers) == 0 {
		return nil, ErrNotFound
	}
	return servers, nil
}

// parseDHCPPacketDNS 解析 `ipconfig getpacket <interface>` 输出中的
// `domain_name_server (ip_mult): {a, b}`。
func parseDHCPPacketDNS(output string) []netip.Addr {
	var (
		servers []netip.Addr
		seen    = map[netip.Addr]struct{}{}
	)
	scanner := bufio.NewScanner(strings.NewReader(output))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(line, "domain_name_server") {
			continue
		}
		_, value, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		value = strings.Trim(strings.TrimSpace(value), "{}")
		for _, field := range strings.Split(value, ",") {
			server, err := netip.ParseAddr(strings.TrimSpace(field))
			if err != nil {
				continue
			}
			server = server.Unmap()
			if _, exists := seen[server]; exists {
				continue
			}
			seen[server] = struct{}{}
			servers = append(servers, server)
		}
	}
	return servers
}

func parseScopedDNS(output string, interfaceIndex int) []netip.Addr {
	type resolverBlock struct {
		interfaceIndex int
		scoped         bool
		servers        []netip.Addr
	}

	var (
		block   resolverBlock
		servers []netip.Addr
		seen    = map[netip.Addr]struct{}{}
	)
	flush := func() {
		if block.interfaceIndex != interfaceIndex || !block.scoped {
			return
		}
		for _, server := range block.servers {
			if _, exists := seen[server]; exists {
				continue
			}
			seen[server] = struct{}{}
			servers = append(servers, server)
		}
	}

	scanner := bufio.NewScanner(strings.NewReader(output))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		switch {
		case strings.HasPrefix(line, "resolver #"):
			flush()
			block = resolverBlock{}
		case strings.HasPrefix(line, "nameserver["):
			if _, value, ok := strings.Cut(line, ":"); ok {
				if server, err := netip.ParseAddr(strings.TrimSpace(value)); err == nil {
					block.servers = append(block.servers, server.Unmap())
				}
			}
		case strings.HasPrefix(line, "if_index"):
			if _, value, ok := strings.Cut(line, ":"); ok {
				if fields := strings.Fields(value); len(fields) > 0 {
					index, _ := strconv.Atoi(fields[0])
					block.interfaceIndex = index
				}
			}
		case strings.HasPrefix(line, "flags"):
			block.scoped = strings.Contains(line, "Scoped")
		}
	}
	flush()

	return servers
}
